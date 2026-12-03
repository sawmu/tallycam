# Apple system validation · 20 November 2026

**Stage 6 is implemented. Stage 7 physical release approval is open.** The Mac hosted these trials. The iPad Pro 13-inch (M5) and iPhone 18 Pro ran in the iOS 27 simulator. All switcher observations in the trials came from fixtures.

## What the iPad can do

The universal mobile app starts in Camera Operator mode. A successful Mac authentication supplies the permitted modes. With a Director grant, the iPad can switch to Director, see program and preview across cameras, inspect switcher health and mapped inputs, create/edit/delete cameras, assign paired devices, send preset or custom cues, inspect per-device delivery and view its measured round-trip latency. Switching modes opens a fresh authenticated connection using the same Keychain identity. The Mac checks the grant, session, epoch and expected resource version. A downgrade disconnects the old session and returns the tablet to an operator-scoped snapshot. Host trust, switcher endpoints and administrative grants are managed on the Mac.

## Automated evidence

| Check | Observed result |
| --- | --- |
| Mixed Apple session | In one Mac-hosted production, the iPad assigned the connected iPhone to a camera and sent a targeted cue. The iPhone received tally, acknowledged the cue and replied. The iPad saw the acknowledgement and reply, and the Mac recorded one acknowledgement and one reply. Both simulator test processes passed. |
| QR enrolment | The Mac generated a one-use QR using its production renderer. Both mobile simulators decoded the image using Core Image, verified the private CA, paired over TLS and reauthenticated with the saved credential. This exercised image decoding and pairing. Optical focus, reflections, distance and camera permission require a handset. |
| Interrupted connection | A loopback relay dropped traffic on the mobile link while the Mac and synthetic switcher continued running. The iPhone cleared its live stream and displayed UNKNOWN in 2.83 s. The iPad did so in 2.84 s. Both automatically reauthenticated and restored a fresh camera snapshot with the original identity and one copy of the acknowledged cue. These are individual measurements. |
| Mac session recovery with an active mobile client | In separate iPhone and iPad trials, the Mac queued a cue during a mobile link outage. The test reconstructed the Director host from its SQLite database, restored its TLS identity and reopened the same port. The iPhone cleared stale tally in 2.73 s and the iPad in 2.83 s. Each running mobile app kept tally UNKNOWN during the outage, rejoined the same session under a new epoch, recovered fresh tally and retained its earlier acknowledgement. Each device received and acknowledged one copy of the queued cue. This exercised host reconstruction inside a Mac test process. |
| Authorisation and concurrent edits | An authorised tablet created a camera and received a version conflict on a stale write. Switching to Operator removed the fleet view. The Mac downgraded an active Director, and the tablet recovered in Operator mode. The session suite also exercised two directors editing the same resource and denial of operator writes. |
| Accessibility | XCTest audited element descriptions and touch target regions on the unpaired tally screen and pairing form. Both checks passed on the iPhone and iPad simulators. |
| Layout and lifecycle | Signed simulator UI tests used portrait and landscape, full-screen tally, talkback and the pairing form. The authorised iPad dashboard rendered with live records at 1,194 and 480 points. The signed Mac view test rendered all seven screens. Background/foreground recovery used an acknowledged message. |
| Security and durability | All six native TLS trials passed, including rejection for incorrect CA, pin and hostname. The suite exercised one-use pairing, rate limits, revocation, restart, a killed SQLite writer, duplicate command IDs and late receipts. Independent schema validation passed 40 structured frame fixtures. |
| Switchers | The vMix HTTP fixture verified inventory, cuts, blackout, recovery, reconnect and access denial. ATEM tests exercised native input IDs, stale observations and unsupported models. The installed ATEM SDK discovery factory was available. |

## Capacity trial

Each release process ran one simulated director and the remaining devices as operators, two synthetic sources, 24 transitions, a switcher disconnect, a group cue and reconnects. Latency measures in-process source transition through client state application. Fleet resync measures processing across the fleet with virtual retry delays. Peak RSS and CPU use the macOS time utility. Production network capacity requires physical measurements.

| Devices | Acknowledged | p50 / p95 / p99 (ms) | Fleet invalidation (ms) | Fleet resync (ms) | CPU user + sys (s) | Peak RSS (MiB) |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 8 | 7/7 | 0.299 / 0.832 / 2.439 | 0.443 | 3.542 | 0.06 | 11.8 |
| 16 | 15/15 | 0.459 / 0.794 / 3.386 | 0.769 | 7.070 | 0.11 | 13.5 |
| 32 | 31/31 | 0.886 / 1.651 / 6.330 | 1.701 | 14.851 | 0.21 | 16.4 |
| 64 | 63/63 | 1.880 / 5.363 / 13.111 | 3.226 | 33.629 | 0.43 | 22.3 |
| 128 | 127/127 | 3.407 / 6.446 / 25.112 | 6.400 | 71.765 | 0.88 | 34.5 |

## Physical release gate

A signed build and synthetic load tests establish software behaviour. Closing the release gate requires a named switcher model and firmware, physical iPhone and iPad, agreed timing and capacity thresholds, and owner acceptance. The outstanding venue run covers camera scanning, LAN permission denial, Wi-Fi loss and rejoin, WAN removal, switcher unplug/restart, Mac sleep/wake, device lock/unlock, accessibility and sustained load. Compare switcher indicators with each screen using a common time reference and record stale-live duration, missed or duplicate cues and recovery time. Android remains gated on that record.

## Repeat the mixed-device trial

Use installed iPhone and iPad simulator UUIDs for the two variables. The first command builds both simulator test bundles. The Swift tests start isolated listeners and clean up the temporary grants, QR images and databases.

```sh
export TALLYCAM_STAGE5_SIMULATOR="iPhone-simulator-UUID"
export TALLYCAM_STAGE6_SIMULATOR="iPad-simulator-UUID"
xcodebuild -project TallyCam.xcodeproj -scheme 'TallyCam Operator' -derivedDataPath .build/iphone -destination 'generic/platform=iOS Simulator' build-for-testing
swift test -c release
TALLYCAM_STAGE5_SIMULATOR="$TALLYCAM_STAGE6_SIMULATOR" TALLYCAM_STAGE6_TABLET=1 swift test -c release --filter OperatorTests.testPairedIPhoneSimulator
swift run -c release tallycam-sim 8 16 32 64 128
scripts/test-wss.sh
```
