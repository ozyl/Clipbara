import Foundation
import Observation
import os

@MainActor
@Observable
final class LinkPreviewStore {
    nonisolated static let automaticDefaultsKey = "automaticallyPreviewsLinks"

    private struct Request {
        let id = UUID()
        var waiters: [UUID: Waiter] = [:]
        var task: Task<Void, Never>?
    }

    private struct Waiter {
        let continuation: CheckedContinuation<LinkPreview, any Error>
        let shouldStart: @MainActor () -> Bool
    }

    private static let cacheLimit = 48 * 1_024 * 1_024
    private static let concurrencyLimit = 3
    private let loader: LinkPreviewLoader
    private var previews: [URL: LinkPreview] = [:]
    @ObservationIgnored private var cacheOrder: [URL] = []
    @ObservationIgnored private var cacheSize = 0
    @ObservationIgnored private var failures: [URL: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var requests: [URL: Request] = [:]
    @ObservationIgnored private var queued: [URL] = []
    @ObservationIgnored private var running = 0

    init(loader: LinkPreviewLoader = LinkPreviewLoader()) {
        self.loader = loader
    }

    func cached(_ url: URL) -> LinkPreview? {
        previews[url]
    }

    func load(
        _ url: URL,
        retry: Bool = false,
        shouldStart: @escaping @MainActor () -> Bool = { true }
    ) async throws -> LinkPreview {
        try Task.checkCancellation()
        if let preview = cached(url) { return preview }
        if !retry, requests[url] == nil, let until = failures[url], until > .now {
            throw URLError(.resourceUnavailable)
        }

        let waiter = UUID()
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                if requests[url] == nil {
                    requests[url] = Request()
                    queued.append(url)
                }
                requests[url]?.waiters[waiter] = Waiter(continuation: continuation) {
                    !cancelled.withLock { $0 } && shouldStart()
                }
                startNext()
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
            Task { @MainActor in self.cancel(waiter, for: url) }
        }
    }

    private func startNext() {
        while running < Self.concurrencyLimit, !queued.isEmpty {
            let url = queued.removeFirst()
            guard let id = requests[url]?.id else { continue }
            running += 1
            requests[url]?.task = Task { [loader] in
                // Visibility may have changed while all request slots were occupied.
                guard hasInterestedWaiters(for: url, id: id) else {
                    finish(url, id: id, result: .failure(CancellationError()))
                    return
                }
                let result: Result<LinkPreview, any Error>
                do {
                    result = .success(try await loader.load(url))
                } catch {
                    result = .failure(error)
                }
                finish(url, id: id, result: result)
            }
        }
    }

    private func hasInterestedWaiters(for url: URL, id: UUID) -> Bool {
        guard let request = requests[url], request.id == id else { return false }
        for (waiterID, waiter) in request.waiters where !waiter.shouldStart() {
            cancel(waiterID, for: url)
        }
        return requests[url]?.id == id
    }

    private func cancel(_ waiter: UUID, for url: URL) {
        guard let removed = requests[url]?.waiters.removeValue(forKey: waiter) else { return }
        if requests[url]?.waiters.isEmpty == true {
            requests.removeValue(forKey: url)?.task?.cancel()
            queued.removeAll { $0 == url }
        }
        removed.continuation.resume(throwing: CancellationError())
    }

    private func finish(_ url: URL, id: UUID, result: Result<LinkPreview, any Error>) {
        running -= 1
        defer { startNext() }
        // A new viewer may have requested the same address after the old task was cancelled.
        guard requests[url]?.id == id, let request = requests.removeValue(forKey: url) else { return }

        switch result {
        case .success(let preview):
            failures.removeValue(forKey: url)
            cache(preview, for: url)
        case .failure:
            if failures.count >= 64, let oldest = failures.min(by: { $0.value < $1.value })?.key {
                failures.removeValue(forKey: oldest)
            }
            failures[url] = .now + .seconds(30)
        }

        for waiter in request.waiters.values {
            waiter.continuation.resume(with: result)
        }
    }

    private func cache(_ preview: LinkPreview, for url: URL) {
        let size = cacheCost(of: preview)
        guard size <= Self.cacheLimit else { return }
        while cacheOrder.count >= 64 || cacheSize + size > Self.cacheLimit {
            if let removed = previews.removeValue(forKey: cacheOrder.removeFirst()) {
                cacheSize -= cacheCost(of: removed)
            }
        }
        cacheOrder.append(url)
        previews[url] = preview
        cacheSize += size
    }

    private func cacheCost(of preview: LinkPreview) -> Int {
        switch preview.content {
        case .image(let image): image.bytesPerRow * image.height
        case .webpage(_, _, let image): image.map { $0.bytesPerRow * $0.height } ?? 0
        }
    }
}
