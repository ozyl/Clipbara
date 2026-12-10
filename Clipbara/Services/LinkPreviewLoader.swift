import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers
@preconcurrency import libxml2
import os

struct LinkPreview: Sendable {
    enum Content: Sendable {
        case image(CGImage)
        case webpage(title: String, description: String?, image: CGImage?)
    }

    let content: Content
}

struct LinkPreviewLoader: Sendable {
    private static let htmlByteLimit = 256 * 1024
    private static let imageByteLimit = 10 * 1024 * 1024
    private static let imagePixelLimit = 40_000_000
    private static let thumbnailSize = 1_600
    private static let redirectLimit = 3
    private static let timeout: TimeInterval = 8

    private let session: URLSession

    init(protocolClasses: [AnyClass] = []) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = protocolClasses
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = Self.timeout
        configuration.timeoutIntervalForResource = Self.timeout
        session = URLSession(configuration: configuration)
    }

    static func eligibleURL(_ text: String?) -> URL? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.contains(where: \.isWhitespace),
              var components = URLComponents(string: text),
              components.scheme?.lowercased() == "https",
              components.user == nil, components.password == nil,
              let rawHost = components.host?.lowercased() else { return nil }

        let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        var address = in_addr()
        guard host.contains("."), !host.contains(":"),
              !host.hasSuffix(".local"), !host.hasSuffix(".localhost"),
              inet_aton(host, &address) == 0 else { return nil }

        components.fragment = nil
        return components.url
    }

    static func redirectRequest(_ request: URLRequest, count: Int) -> URLRequest? {
        guard count <= redirectLimit, let url = eligibleURL(request.url?.absoluteString) else { return nil }
        return URLRequest(url: url)
    }

    func load(_ url: URL) async throws -> LinkPreview {
        let resource = try await fetch(url)
        try Task.checkCancellation()
        switch resource.kind {
        case .image:
            guard let image = Self.decodeImage(resource.data) else { throw PreviewError.invalidImage }
            return LinkPreview(content: .image(image))
        case .html:
            let metadata = PageMetadata(data: resource.data, charset: resource.charset)
            let title = metadata.title ?? resource.url.host ?? resource.url.absoluteString
            var image: CGImage?
            if let address = metadata.imageURL(relativeTo: resource.url),
               let cover = try? await fetch(address, imageOnly: true) {
                image = Self.decodeImage(cover.data)
            }
            try Task.checkCancellation()
            return LinkPreview(content: .webpage(title: title, description: metadata.description, image: image))
        }
    }

    private enum ResourceKind {
        case html
        case image
    }

    private struct Resource {
        let kind: ResourceKind
        let data: Data
        let url: URL
        let charset: String?
    }

    private enum PreviewError: Error {
        case invalidResponse
        case unsupportedType
        case imageTooLarge
        case invalidImage
    }

    private func fetch(_ url: URL, imageOnly: Bool = false) async throws -> Resource {
        guard let url = Self.eligibleURL(url.absoluteString) else { throw PreviewError.invalidResponse }
        let (bytes, response) = try await session.bytes(for: URLRequest(url: url), delegate: PreviewRequestDelegate())
        defer { bytes.task.cancel() }
        guard let response = response as? HTTPURLResponse,
              (200..<300).contains(response.statusCode),
              let finalURL = Self.eligibleURL(response.url?.absoluteString),
              let mime = response.mimeType?.lowercased() else { throw PreviewError.invalidResponse }

        let kind: ResourceKind
        let limit: Int
        if mime.hasPrefix("image/"), mime != "image/svg+xml" {
            kind = .image
            limit = Self.imageByteLimit
            if response.expectedContentLength > limit { throw PreviewError.imageTooLarge }
        } else if !imageOnly, mime == "text/html" || mime == "application/xhtml+xml" {
            kind = .html
            limit = Self.htmlByteLimit
        } else {
            throw PreviewError.unsupportedType
        }

        var data = Data()
        for try await byte in bytes {
            if data.count == limit {
                if kind == .image { throw PreviewError.imageTooLarge }
                break
            }
            data.append(byte)
        }
        return Resource(kind: kind, data: data, url: finalURL, charset: response.textEncodingName)
    }

    private static func decodeImage(_ data: Data) -> CGImage? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              let identifier = CGImageSourceGetType(source) as String?,
              identifier != UTType.svg.identifier, identifier != UTType.pdf.identifier,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= imagePixelLimit / height else { return nil }

        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: thumbnailSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary)
    }
}

private final class PreviewRequestDelegate: NSObject, URLSessionTaskDelegate {
    private let redirects = OSAllocatedUnfairLock(initialState: 0)

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        let count = redirects.withLock {
            $0 += 1
            return $0
        }
        return LinkPreviewLoader.redirectRequest(request, count: count)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            return (.performDefaultHandling, nil)
        }
        return (.cancelAuthenticationChallenge, nil)
    }
}

private struct PageMetadata {
    private var pageTitle: String?
    private var openGraphTitle: String?
    private(set) var description: String?
    private var image: String?
    private var secureImage: String?

    var title: String? { openGraphTitle ?? pageTitle }

    init(data: Data, charset: String?) {
        let flags = HTML_PARSE_NONET.rawValue | HTML_PARSE_NOERROR.rawValue
            | HTML_PARSE_NOWARNING.rawValue | HTML_PARSE_NODEFDTD.rawValue
        let document = data.withUnsafeBytes { buffer in
            htmlReadMemory(buffer.bindMemory(to: CChar.self).baseAddress, Int32(buffer.count), nil, charset, Int32(flags))
        }
        guard let document else { return }
        defer { xmlFreeDoc(document) }

        var head = xmlDocGetRootElement(document)?.pointee.children
        while let node = head, Self.name(of: node) != "head" {
            head = node.pointee.next
        }
        var child = head?.pointee.children
        while let node = child {
            read(node)
            child = node.pointee.next
        }
    }

    func imageURL(relativeTo base: URL) -> URL? {
        for text in [secureImage, image].compactMap({ $0 }) {
            if let url = URL(string: text, relativeTo: base)?.absoluteURL,
               let eligible = LinkPreviewLoader.eligibleURL(url.absoluteString) {
                return eligible
            }
        }
        return nil
    }

    private mutating func read(_ node: xmlNodePtr) {
        switch Self.name(of: node) {
        case "title":
            if pageTitle == nil { pageTitle = Self.clean(Self.takeString(xmlNodeGetContent(node)), limit: 300) }
        case "meta":
            guard let property = Self.takeString(xmlGetProp(node, "property"))?.lowercased(),
                  let value = Self.takeString(xmlGetProp(node, "content")) else { return }
            switch property {
            case "og:title":
                if openGraphTitle == nil { openGraphTitle = Self.clean(value, limit: 300) }
            case "og:description":
                if description == nil { description = Self.clean(value, limit: 600) }
            case "og:image":
                if image == nil { image = Self.imageAddress(value) }
            case "og:image:secure_url":
                if secureImage == nil { secureImage = Self.imageAddress(value) }
            default:
                break
            }
        default:
            break
        }
    }

    private static func name(of node: xmlNodePtr) -> String? {
        guard node.pointee.type == XML_ELEMENT_NODE, let name = node.pointee.name else { return nil }
        return String(cString: name)
    }

    private static func takeString(_ value: UnsafeMutablePointer<xmlChar>?) -> String? {
        guard let value else { return nil }
        defer { xmlFree(value) }
        return String(cString: value)
    }

    private static func clean(_ value: String?, limit: Int) -> String? {
        guard let words = value?.split(whereSeparator: \.isWhitespace), !words.isEmpty else { return nil }
        return String(words.joined(separator: " ").prefix(limit))
    }

    private static func imageAddress(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
