# TallyCam Stage 1 architecture review

**19 November 2026 · Ready for design review.** The supplied TallyCam directory was empty at inspection. No existing application, dependency or test suite was available to preserve or qualify. The proposed architecture gives one Mac authority over each production. A camera may show PROGRAM only while its assigned source and its connection to that Mac remain trustworthy. Stage 2 should prove that rule, authenticated reconnection and per-device message delivery with a simulator. Android development follows the physical Apple validation gate.

**Implementation update.** The [Stage 6 and Stage 7 record](Apple%20system%20validation.md) covers the dual-mode iPad app, automated Apple trials and the open physical release gate. The [Stage 5 iPhone report](Stage%205%20verification.md) covers the operator app and Mac-to-simulator verification. The [Stage 4 Mac Director report](Stage%204%20verification.md) records the local host, signed app and outstanding field checks. The [Stage 2 protocol report](Stage%202%20verification.md) and [Stage 3 switcher report](Stage%203%20switcher%20verification.md) record implementation evidence and outstanding physical gates. The inventory below describes the original Stage 1 inspection.

| Companion specification | Review content |
| --- | --- |
| [Switcher compatibility and tally](../research_notes/TallyCam%20architecture%20review/switchers.md) | Eleven candidate profiles cover every requested manufacturer and an additional documented interface. Includes vendor sources, licensing gaps, adapter lifecycle, tally decision table and exact-model qualification. |
| [Wire protocol, security and Talkback](../research_notes/TallyCam%20architecture%20review/protocol.md) | Versioned envelope, example frame, payload catalogue, pairing, roles, ordering, reconnect, delivery state machine, expiry, retention and shared test vectors to implement. |
| [Platforms, hosting and validation](../research_notes/TallyCam%20architecture%20review/platforms.md) | Deployment floors, native framework availability, server and client boundaries, storage, screen behavior, load profile and physical test scenarios. |

## Repository and deployment baseline

| Initial check | Observed result | Consequence |
| --- | --- | --- |
| Directory and hidden files | `pwd` resolved to `/Applications/XAMPP/xamppfiles/htdocs/tallycam`. Initial `ls -la` showed only the two dot entries. | No targets, source, implemented features, project files, dependency manifests, lockfiles, build scripts, CI or tests existed. All software modules below are proposed. |
| Source control | `git rev-parse --show-toplevel` reported no repository here or in a parent directory. | No tracked revision or history was available for inspection. |
| Apple toolchain | `uname -sm`, `sw_vers`, `swift --version` and `xcodebuild -version` reported an arm64 Mac, macOS 27.2, Apple Swift 6.4 and Xcode 27.0. `xcodebuild -showsdks` listed macOS, iOS and iOS Simulator 27.0. | Propose Swift 6 language mode, SwiftUI, Network, Security and system SQLite. Put runtime data in the app container and secrets in Keychain, outside the XAMPP document root. |
| Apple deployment | Local SDK settings accept macOS 12.0–27.0.99 and iOS/iPadOS 15.0–27.0.99 deployment targets. `xcrun simctl list runtimes` listed iOS 18.3.1 and 27.0. | Proposed floors are macOS 14 and iOS/iPadOS 17. Verify minimum and current devices, signing, privacy prompts and vendor binaries. |
| Android toolchain | The shell resolved a Java launcher. Gradle, adb, kotlinc and sdkmanager were absent from the inspected PATH. | Propose minimum API 29 for native TLS 1.3. Confirm the fleet and pin compatible dependency versions at Stage 8. [Android TLS availability](https://developer.android.com/reference/javax/net/ssl/SSLSocket) |

Stage 1 produced documentation only. There was no project build or test command to run. No application build, simulator scenario, hardware session, throughput measurement or compatibility pass is recorded.

## One Mac owns configuration and live state

```text
Video switchers ── vendor LAN ──► one read-only adapter per switcher
                                              │ normalized observations
                                              ▼
Mac director UI ── authorised commands ──► session coordinator ◄──► SQLite
                                              │                    Keychain
                                       WSS on production LAN
                                  ┌───────────┼────────────┐
                                iPhone       iPad       Android
                               operator    dual mode   phone/tablet
```

The Mac may use Ethernet for switchers and a separate interface for clients. Normal operation requires only reachable local endpoints. Bonjour advertises the selected listener as `_tallycam._tcp`. Android later resolves it using NSD. Manual IP/hostname and port work on routed networks that block multicast and permit unicast. Every route still requires pinned TLS and an authorised device. [Apple Network listener](https://developer.apple.com/documentation/network/nwlistener) · [Android NSD](https://developer.android.com/develop/connectivity/wifi/use-nsd)

| Proposed boundary | Responsibility and invariants |
| --- | --- |
| Domain and Protocol | Pure value types, stable IDs, tally reducer, role-scoped records and versioned JSON. Swift packages serve Apple. Schemas and language-neutral fixtures govern Kotlin. |
| Adapters | One cancellable driver per configured switcher. Expose connection test, connect/disconnect, capabilities, discovered or mapped inputs, baseline, ordered observations, freshness and structured errors. Vendor credentials and packets terminate here. |
| ServerCore | Serialize observations and commands from Mac and remote directors. Check role, epoch and expected resource version at commit. Bind cameras to a switcher UUID plus opaque input ID. Assign zero or one camera per session device, multiple devices per camera, and many-to-many camera groups. |
| Storage and Security | SQLite transactions commit configuration, device grants, presets, immutable messages, per-device delivery and deduplication records. Keychain protects private keys and switcher credentials. Recover the logical session with a fresh epoch. Rebuild observations and online status from live evidence. |
| AppleTransport and ClientCore | Serve scoped snapshots and ordered deltas over TLS WebSocket. Bound queues per connection. Clients own their durable inbox/receipts, foreground lifecycle, snapshot installation and connection-health display. |
| Native presentation | SwiftUI Mac director and universal iPhone/iPad app use main-actor view models. After Stage 7, Kotlin/Compose clients use Coroutines, Kotlin Serialization, NSD, an evaluated Ktor engine and Room for durable inbox/receipts. |

### Switcher qualification and tally

**Proposed first adapter: vMix 28 on Windows, primary Program and Preview bus selection.** Read the GUID-labelled inventory and both bus selections in the same XML response. Match each bus number to its GUID within that sample so a reorder cannot redirect a camera. Qualify polling and semantics on an exact build. Restrict use to validated main-bus shows. Surface UNKNOWN for observable disqualifying modes, including fade to black until qualified. A composite or nested source needs a separately validated contribution model before claiming camera visibility. The proposed first physical candidate is **ATEM Mini Pro**, subject to SDK rights, runtime access, exact firmware and an available unit. Every compatibility entry remains untested. [vMix 28 API](https://www.vmix.com/help28/DeveloperAPI.html) · [ATEM SDK manual](https://documents.blackmagicdesign.com/DeveloperManuals/ATEMSDKManual.pdf)

Check the client stream, source freshness, switcher epoch and assignment before evaluating flags. On failure show **UNKNOWN** with cause and connection status. Confirmed Program takes precedence even when Preview is also true. Show **red PROGRAM**, **green PREVIEW**, and **grey STANDBY**. An unresolved Program flag prevents a Preview result. An unresolved Preview flag prevents Standby when Program is false. Show **amber** with its configured meaning only when that indication is valid and both higher flags are false. A messaging-only device displays an explicit label and retains its inbox. [Adapter contract and tally table](../research_notes/TallyCam%20architecture%20review/switchers.md)

Invalidate the affected cameras as soon as the host detects switcher failure or a source deadline expires. A reassignment clears the previous value in the same transaction. A client that loses the Mac, detects a gap or resumes from suspension shows UNKNOWN until it installs a fresh snapshot. The initial peer heartbeat and lease proposals are 1 s and 3 s. Source freshness requires separate evidence from each adapter, including during an unchanged live shot.

### Protocol, trust and messaging

Use the WebSocket subprotocol `tallycam.v1` over TLS 1.3. A local Server Administrator issues a single-use, two-minute QR invitation carrying the Mac's stable ID, a local CA fingerprint and random secret. The device verifies the CA and stable certificate name before sending the secret. Manual first pairing can transfer the same trusted invitation offline. Apple uses non-synchronizing Keychain storage. Android encrypts credentials with a Keystore-backed key. Revocation invalidates the verifier, disconnects existing sockets and denies queued work. Document each vendor link's independent security properties. [TLS 1.3](https://www.rfc-editor.org/rfc/rfc8446.html) · [Service identity](https://www.rfc-editor.org/rfc/rfc9525.html)

Every JSON envelope carries version, type, ID, logical session, epoch, sender, timestamp and a typed payload. After authentication, atomically install a role-filtered snapshot. Each later change names its stream and previous/next sequence. Changes invisible to the operator consume no sequence on that stream. Concurrent directors edit against persistent resource versions. Retry transient failures with bounded jitter. Revocation, trust mismatch or denied permission requires corrective action. Display measured round-trip time and heartbeat age separately from switcher confirmation age. [Wire catalogue and recovery rules](../research_notes/TallyCam%20architecture%20review/protocol.md)

For **Camera Talkback**, expand one camera, selected cameras, a group or all cameras into a unique set of recipient devices at send time. Support explicitly addressed messaging-only devices. Atomically commit the frozen audience, immutable text, message ID and outbox. Eligible offline recipients may receive on reconnect while still authorised and in scope. Devices joining later do not inherit the message. Operators can acknowledge, send a quick reply or compose a reply to the originating authorised director. Each reply has its own delivery history.

| Per-device state | Evidence |
| --- | --- |
| Sent | Mac durably accepts the message for this recipient. |
| Delivered | Recipient app saves the unique inbox entry and returns a receipt. |
| Seen | App visibly presents the message in the foreground. |
| Acknowledged | Recipient explicitly acknowledges it. |
| Failed | An undelivered message expires, exhausts its retry budget, loses its route/grant or reaches session closure. Preserve the reason and any later verified receipt evidence. |

Propose five delivery attempts, a 24-hour delivery horizon and seven days of body retention. A shorter optional expiry suppresses new offers and live presentation. Durable receipt queues, stable message IDs and compact server tombstones handle retries after a crash. Seed editable presets with **STANDBY, GET READY, GO LIVE, HOLD SHOT, WIDE SHOT, CLOSE UP, CHECK AUDIO, CHANGE ANGLE, RESET POSITION, THANK YOU**. “GO LIVE” sends text to a TallyCam operator and has no effect on switcher state.

### Controls follow role and device

The **Mac Dashboard** shows cameras, groups, input, connection, tally and quick sends. **Switcher Manager** handles model/profile, endpoint, connection test, discovery and capabilities. **Camera Manager** handles names, assignments, devices and group membership. **Message Centre** handles recipient selection, presets, replies, receipts and history. **Device Manager** handles pairing, roles, assignments and revocation. **Network Diagnostics** shows endpoints, heartbeat, source age, measured latency and recovery guidance. **Session Management** starts, stops and recovers a production. The local Server Administrator manages trust and sessions. Directors manage production resources under their grants. Operators read their assigned view and act on their own messages.

On **iPhone** and later **Android phones**, keep the camera name, explicit tally word, source and connection status dominant. Reserve a separate Talkback/reply area through rotation and keyboard use. On **iPad** and later **Android tablets**, expose authorised Operator and Director modes at launch. A landscape-first director dashboard provides multi-camera monitoring, switcher and device overview, assignments, messaging, receipt status and diagnostics. Changing mode preserves pairing and discards out-of-scope records. Dark backgrounds, legible state text and secondary shapes distinguish every state. Empty, loading, disconnected, reconnecting, denied and error screens explain the next available action. Verify lock/resume, large text, keyboard navigation, screen readers and readability at camera distance. [Platform and screen design](../research_notes/TallyCam%20architecture%20review/platforms.md) · [Apple local network privacy](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy)

## Milestones and release evidence

Only the Stage 1 documents exist today. The paths below identify proposed ownership. Each stage builds on acceptance of the preceding stage. Record simulated runs, actual switcher-software runs and physical hardware tests separately.

| Stage and objective | Scope and affected files/modules | Dependencies and risk | Acceptance criteria and verification |
| --- | --- | --- | --- |
| **1 · Review the design** | Inventory, topology, vendor matrix, wire protocol, security, tally, Talkback, screens and gates in this report and three companion documents. | Initial inspection, brief and vendor material. Risk of mistaking documentation for field evidence. | Reconcile inventory, follow source and document links, inspect the sample frame and review open decisions. The milestone ends with a reviewable design. |
| **2 · Prove the protocol and simulator** | Draft 2020-12 schemas and shared fixtures in `protocol/v1/`. Swift Domain, Protocol, mock switcher and simulated clients. | Reviewed Stage 1, test clock and working local TLS identity. Ambiguous fields or replay can produce divergent state. | Run positive/negative Swift conformance and deterministic transcripts for simultaneous flags, unknown state, colliding input IDs, assignments, authorisation, receipts, restart, deduplication and snapshot loss. Exercise actual pinned WSS on Mac. Record load baselines. |
| **3 · Qualify the first adapter** | `Adapters/Core`, `Adapters/Mock`, `Adapters/vMix`, trace fixtures and compatibility record. | Licensed Windows installation and exact vMix build. Reordering or unqualified bus semantics can report the wrong camera. | Compare inventory, cuts, transition behavior, reorder, loss and recovery to vMix indicators. Replay samples, record scope, latency and source deadline. Identify any unqualified modes. Physical claims need a separate exact-device run. |
| **4 · Host productions on Mac** | `Apps/MacDirector`, ServerCore, Storage, Security, AppleTransport and diagnostics. All seven Mac screens. | Tested protocol/adapter, signing, database migrations and usable Keychain. Concurrent writes and crashes can split state. | Run signed UI/integration tests with multiple peers. Verify grant enforcement, conflicting edits, multi-device assignments, outbox recovery and offline hosting. Terminate during commit, restart, unplug one switcher and remove WAN. |
| **5 · Operate from iPhone** | `Apps/AppleMobile/Operator`, shared ClientCore, pairing, inbox and reply controls. | Mac host, signed physical iPhone and reachable LAN. Suspension or keyboard use can hide or preserve stale tally. | Verify initial pairing, discovery/manual joins, all states, custom replies and acknowledgements. Exercise rotation, denied LAN permission, Wi-Fi interruption and lock/resume in UI tests and on a physical phone. |
| **6 · Direct from iPad** | `Apps/AppleMobile/Director`, adaptive views and authorised subscriptions. | Operator client, server grants and several enrolled directors. Races and role changes can expose stale data. | Switch modes with the same identity, reduce grants mid-session and race an edit from two directors. Verify multi-camera monitoring, management, receipt status and diagnostics in landscape and split view. |
| **7 · Validate the Apple system** | `Validation/Apple`, capacity harness, physical qualification and gate record. | Stages 2–6, exact supported switcher setup, physical Mac/iPhone/iPad and agreed thresholds. Wi-Fi and vendor behavior can diverge from simulation. | Complete the offline, failure, security, usability and capacity trials below. Record expected/actual results and resolve critical defects. Obtain explicit acceptance of the measured configuration before Android development. |
| **8 · Implement interoperable Android clients** | `Android/app`, protocol, storage, NSD, phone/tablet UI and shared fixture runner. | Passed Stage 7, qualified libraries and physical devices. Trust evaluators, serializers, permissions and background behavior differ. | Swift and Kotlin agree on shared valid/invalid frames and final transcript states. Verify phone operator and tablet dual mode on real Mac, including pin mismatch, permission denial, reconnect, receipts and safe resync. |
| **9 · Qualify the mixed beta** | `Validation/Beta`, compatibility matrix, capacity and issue reports. | Qualified Apple/Android builds, mixed fleet and multiple switchers. Extrapolating simulator capacity can mislead operators. | Run mixed sessions with overlapping input numbers, multiple devices per camera, groups, simultaneous directors and bidirectional messaging. Exercise restart, extended WAN-off operation and radio failures. Publish evidenced configurations and residual defects. |

At **8, 16, 32 and 64 devices**, record the physical/simulated mix, topology, hardware, software/firmware, traffic and duration. Reconnect the fleet, edit assignments, send group Talkback and interrupt one switcher. Measure p50/p95/p99 source-to-render latency with a common clock or optical reference, maximum time to UNKNOWN, resync time, delivery accuracy, CPU, memory and queue growth. Agree workload, soak duration and thresholds before qualification. Go above 64 only where resources permit. Supported capacity follows the actual passing results.

The **Apple release gate** requires an exact physical switcher profile demonstrated end to end with Mac, iPhone and iPad. If Stage 3 qualifies only software, implement and validate a permitted physical profile before this gate. Record WAN-off operation, switcher and host restart, Mac sleep, Wi-Fi interruption, role downgrade, revocation, duplicate offers, concurrent directors and accessible display. Require zero false-live displays beyond the agreed invalidation deadline, zero duplicate message effects, all required security/recovery cases passing and no unresolved critical defects. Each result identifies build, device, expected and observed outcome, evidence, tester and decision owner.

## Decisions for review

| Proposed decision | Rationale | Evidence or choice outstanding |
| --- | --- | --- |
| One Mac authority and transactional session recovery | One commit binds configuration, audience and command result. Fresh observations determine live state after recovery. | Validate disk failure handling, crash recovery, host sleep and locked Keychain access. |
| TLS/JSON with a pinned local CA and QR invitation | Both client families can authenticate the same offline host through DHCP changes. | Qualify native trust evaluation, issuance, renewal and physical pairing. |
| vMix 28 main-bus first, ATEM Mini Pro as first physical candidate | vMix documents an XML source inventory plus active/preview. ATEM documents per-input SDK observations. | Obtain licensed installations, confirm exact firmware, review redistribution terms and book equipment. |
| macOS 14, iOS/iPadOS 17 and later Android API 29 floors | Concrete minimums make dependency selection and fleet qualification testable. | Confirm deployment fleet, signing, architecture coverage, package versions and minimum-OS devices. |
| Per-device receipts and independent peer/source deadlines | Directors can distinguish an offline operator, an unread instruction and a stale switcher. | Agree retry and retention defaults, acceptable latency/freshness, traffic profile and Stage 7 gate owner. |

The first product decision is whether the venue needs primary-bus selection or actual on-air contribution through layers and keyers. That distinction determines which shows can use the proposed vMix profile and what physical qualification must prove.
