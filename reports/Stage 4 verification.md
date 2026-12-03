# Stage 4 · Mac Director and server

The SwiftUI Director hosts a production on a selected local address and port. The seven screens cover camera tally, switcher setup, cameras and groups, Camera Talkback, device permissions, network diagnostics and session lifecycle. A synthetic four-input switcher supports rehearsal. ATEM Mini Pro and vMix 28 use the Stage 3 read-only adapters and inherit their qualification limits.

## Verification on the development Mac

| Check | Evidence |
| --- | --- |
| Three pinned TLS 1.3 WebSocket peers | An independent Python director and two operators paired over loopback. Both operators saw their assigned camera and acknowledged the same cue. The host rejected an operator write and a stale director edit. |
| Restart and revocation | A second host instance reopened the committed database with the same session and a new epoch, resumed on the original port, rejected a revoked credential and delivered a queued cue to the returning operator. Camera tally started unknown until a new observation arrived. |
| Storage | A subprocess exited with dirty pages in a SQLite rollback journal. Reopening recovered the last committed camera. A competing stale writer failed to overwrite a newer configuration. |
| TLS identity | A temporary Keychain account retained the host identity across reload. Renewing the leaf retained the CA fingerprint. The test removed its own item. |
| Signed Mac interface | In-process Xcode tests render the seven screens and attach their images to the result bundle. The separate cross-process XCUITest runner previously timed out enabling macOS automation. |
| Physical qualification | Tests used synthetic switcher evidence and loopback clients. Physical switcher unplug, venue WAN removal, Bonjour discovery from another device and production capacity await field testing. |

## Reproduce

Run these commands from the project directory. The peer test expects a Python 3 interpreter with TLS 1.3 on PATH and uses only the standard library.

```sh
swift test -c release
xcodebuild -project TallyCam.xcodeproj -scheme 'TallyCam Director' -configuration Release -derivedDataPath .build/director build
xcodebuild -project TallyCam.xcodeproj -scheme 'TallyCam Director' -destination 'platform=macOS' -only-testing:DirectorViewTests test
```

The server commits configuration, per-device receipts, pending deliveries and command results to SQLite before sending success. It keeps live source observations and peer leases in memory. The simulator and Mac share the same authorization, tally projection and delivery rules. On this Mac the release bundle uses local ad hoc signing. Distribution signing and notarization are separate release work.
