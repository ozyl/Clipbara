# PasteClip - Claude Code 프로젝트 설정

## 빌드 & 실행

- xcodegen 사용: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodegen generate`
- 빌드: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Clipbara.xcodeproj -scheme Clipbara -configuration Debug build`
- **빌드 성공 후 항상 기존 앱 종료 → 재실행까지 자동으로 수행할 것:**
  ```
  pkill -f Clipbara.app || true
  sleep 1
  open ~/Library/Developer/Xcode/DerivedData/Clipbara-fkhylhcltueskmgbecvzvekxrevf/Build/Products/Debug/Clipbara.app
  ```

## 릴리스 & 배포

1. `Clipbara/Info.plist`의 `CFBundleShortVersionString`, `CFBundleVersion` 버전 업데이트
2. 코드 변경사항 커밋
3. DMG 빌드: `bash scripts/build-release.sh`. 커스텀 빌드는 앱에서 업데이트를 확인하지 않으므로 새 버전을 직접 설치해야 함.
4. GitHub 릴리스 생성 + DMG 업로드 + **업로드 검증**:
   - Homebrew cask는 `Clipbara-v{VERSION}.dmg` 파일명을 사용함. 태그를 푸시할 때 서명된 DMG와 릴리스 노트를 덮어쓰던 `.github/workflows/release.yml`은 다시 추가하지 말 것.
   ```
   git tag v{VERSION} && git push origin v{VERSION}
   cp build/Clipbara-{VERSION}.dmg /tmp/Clipbara-v{VERSION}.dmg
   gh release create v{VERSION} build/Clipbara-{VERSION}.dmg /tmp/Clipbara-v{VERSION}.dmg --title "v{VERSION}" --notes "..."
   ```
   **반드시 업로드 후 두 DMG 모두 검증할 것:**
   ```
   gh release download v{VERSION} -p "Clipbara-*.dmg" -D /tmp/verify --clobber
   shasum -a 256 /tmp/verify/Clipbara-*.dmg  # 두 파일 모두 빌드 스크립트 출력의 SHA256과 일치해야 함
   ```
5. (선택) Homebrew tap 업데이트 (`mobrava/homebrew-tap`):
   - `Casks/pasteclip.rb`의 `version`과 `sha256` 변경 (sha256은 빌드 스크립트 출력에 나옴)
   - Homebrew cask URL은 `Clipbara-v{VERSION}.dmg` (v 접두사 있음) — 4단계에서 이미 함께 업로드됨
   - GitHub API로 업데이트: `gh api repos/mobrava/homebrew-tap/contents/Casks/pasteclip.rb --method PUT ...`
6. Gatekeeper 문제 시: `xattr -cr /Applications/Clipbara.app`

## 프로젝트 규칙

- Swift 6 strict concurrency (`SWIFT_STRICT_CONCURRENCY: complete`)
- macOS 14+ 타겟
- SwiftData 사용 (`#Index`, `#Unique`는 macOS 15 전용이므로 사용 금지)
- KeyboardShortcuts SPM 의존성
- `skipNextChange` 패턴: PasteService 호출 전 ClipboardMonitor.skipNextChange() 필수
- NSPanel(nonactivatingPanel) + NSHostingView로 SwiftUI 호스팅
- **SwiftData 저장 규칙**: 데이터 변경(insert/delete/update) 후 반드시 `try? modelContext.save()` 호출. autosave에 의존하지 말 것
- **뷰 lifecycle 주의**: NSHostingView 내에서 `@Query`를 가진 뷰를 if/else로 조건부 표시하면 파괴/재생성 시 @Query 동기화가 깨질 수 있음. ZStack + opacity 패턴 사용
