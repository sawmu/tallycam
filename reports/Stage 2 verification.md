# Stage 2 protocol and simulator verification

**19 November 2026.** The Swift package built in debug and release on arm64 macOS 27.2 with Swift 6.4 and Xcode 27.0. Fourteen XCTest cases passed with zero failures. Each of the four device trials delivered the group instruction once to every intended inbox and returned one acknowledgement per operator.

## What ran

| Check | Result |
| --- | --- |
| Shared v1 contract | The Swift encoder/decoder passed 45 portable frame vectors spanning all 18 message types, including malformed inputs and direction errors. An independent Python jsonschema 4.19.2 validator checked the Draft 2020-12 schema and all 40 structured vectors. Five additional raw vectors exercise lexical parsing. |
| Mock source and operator state | Virtual-clock transcripts exercised simultaneous Program/Preview, unknown flags, unsupported Amber evidence, a missing baseline, source timeout, generation changes and disconnect. A healthy client heartbeat delivered source invalidation before renewing its peer lease. |
| Session and synchronisation | Verified one-use/expired invitations, incorrect credentials, attempt limits, role enforcement, concurrent-director version conflicts, old connection/epoch rejection, per-role sequence continuity, missing pages, duplicate/gapped deltas, lease expiry and paged replacement of an oversized delta. |
| Talkback and recovery | Verified frozen recipients across a late join, group and direct targeting, reassignment, replies, monotonic receipts, retry exhaustion, expiry and body purge. A host restored from a serialized checkpoint retained the session, message and grants while assigning a new epoch and requiring fresh tally. A restored operator flushed a pending acknowledgement after losing its prior connection. |
| Native TLS WebSocket | Six loopback runs used Network.framework, Security.framework and offline-issued test identities. A schema-valid ping/pong crossed a TLS 1.3 connection using the negotiated tallycam.v1 subprotocol. Three acceptance runs covered first use, a new process with the same identity and a renewed leaf under the original CA. Three rejection runs covered an unrelated CA, wrong fingerprint and wrong reference hostname. Test certificate generation used OpenSSL 3.6.1. |

## Device trials

One release-mode process per row simulated one director and the remaining devices as operators, with two mock switchers both exposing input “1”. The driver ran 24 source transitions, checked camera-specific projections, disconnected one switcher, retried a group command, staggered client reconnects, collected receipts and reassigned a device. One operator was offline when the group instruction was submitted.

| Devices | Operator acknowledgements | Tally samples | p50 / p95 / p99 (ms) | Fleet invalidation (ms) | Fleet resync (ms) | Trial elapsed (ms) | CPU user + sys (s) | Peak RSS (MiB) |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 8 | 7/7 | 96 | 0.278 / 0.413 / 1.860 | 0.373 | 3.232 | 87.198 | 0.08 + 0.00 | 11.8 |
| 16 | 15/15 | 192 | 0.431 / 0.712 / 2.949 | 0.706 | 6.376 | 102.747 | 0.10 + 0.00 | 13.4 |
| 32 | 31/31 | 384 | 0.795 / 1.433 / 5.655 | 1.422 | 13.554 | 197.785 | 0.19 + 0.00 | 16.4 |
| 64 | 63/63 | 768 | 1.566 / 2.956 / 11.244 | 2.956 | 29.753 | 392.895 | 0.38 + 0.00 | 22.5 |

Samples use the host's monotonic clock from submitting the mock source transition through applying it at each affected operator. The first transition includes initial projection replacement. Fleet invalidation covers servicing and checking all peers after an explicit source disconnect. Fleet resync measures local processing while the harness advances reconnection delays on a virtual clock. CPU and peak resident size come from macOS `/usr/bin/time -l` around the already-built executable. These are single-run development baselines.

## Decisions and limits

The schema and fixtures are shared files for Apple and future Kotlin clients. The Swift runtime validates against the bundled schema without downloading a validator. The simulator uses ordered in-process frame delivery, a virtual clock and serialized checkpoints. Per-peer projection comparison coalesces changes between pulls. Oversized deltas trigger paged baselines. Separate WSS trials exercise a real socket on 127.0.0.1 with a stable certificate identity independent of the dialled address.

The load timings exclude Wi-Fi, video-switcher processing, UI rendering and production disk I/O. Checkpoint tests model restart boundaries. Production database crash durability, Keychain provisioning, physical WAN-off operation, actual switcher compatibility, Kotlin conformance and supported device capacity remain open for the corresponding implementation and release gates. The production macOS 14 floor still requires qualification. The memory-only PKCS#12 test harness was exercised on macOS 27.2.

[Run commands](../README.md) · [Protocol and fixtures](../protocol/v1/README.md) · [Stage 1 architecture and milestone gates](TallyCam%20architecture%20review.md)
