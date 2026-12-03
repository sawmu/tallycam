# Stage 3 switcher verification

**19 November 2026.** The first adapter reads vMix 28 main Program and Preview bus selections. Synthetic fixture qualification passed on an arm64 Mac running macOS 27.2 and Swift 6.4. Live Windows edition/build, firmware, physical hardware and venue latency remain unverified. The fixture build identifier `28.0.0.999` is invented.

## What the adapter observes

The adapter sends a parameterless HTTP GET to the configured Web Controller's `/api/` endpoint. It reads inventory, Program and Preview in the same XML document, maps positions to canonical input GUIDs and publishes one complete observation. This preserves a camera's assignment through input reorder and rename. Program wins when both buses select the same GUID. The implementation uses Apple Foundation and independently written parsing code. It ships no vendor SDK or Windows runtime. vMix documents the API and its state format in the versioned guide. [vMix 28 HTTP Web API](https://www.vmix.com/help28/DeveloperAPI.html)

Inspection without a commissioned profile exposes input names, identifiers and the observed build with UNKNOWN tally. The local profile pins the exact build string, full set of input GUIDs, overlay slot count and transition presets. The initial profile admits direct Capture inputs on a fixed, cuts-only main-output show. Fade-to-black, an assigned overlay, changed inventory or transition configuration, and detected layers/extra mixes invalidate the affected switcher. Ambiguous positions, duplicate GUIDs, unresolved bus references and incomplete XML discard the entire sample. A transition preset describes settings. The venue must independently verify cuts-only operation and downstream output routing, and suspend the profile if either changes.

HTTP is plaintext. Use the configured production LAN endpoint. The adapter issues read-only requests, ignores cached responses locally, rejects redirects, bounds XML to 1 MiB and disables external entity resolution. A refused endpoint reports an access error. This profile has no credential-entry flow. [vMix Web Controller settings](https://www.vmix.com/help28/WebSettings.html)

## Lifecycle and timing

The [adapter library](../Sources/SwitcherAdapters/) owns one connection per switcher UUID. Drivers return complete normalized samples with names, flags, scope and observed build. The connection publishes state, generation, sequence and monotonic observation time. A connection test performs an independent read without changing the live subscription. The [vMix driver](../Sources/VMixAdapter/) and scripted mock use the same contract. The existing simulator accepts the normalized read interface and projects it through the existing TallyCam v1 session.

One poll runs at a time. Default delay after a successful read is 250 ms. Each HTTP request has a 1.5 s resource timeout. The source lease is 2 s from the **start** of the successful request. An explicit failure clears the baseline immediately. A watchdog expires it during a pending read, and consumers recheck age when reading tally. Transient failures retry with jitter and a backoff ceiling of 30 s. Reconnect creates a new generation. A superseded callback cannot restore old flags. Access denial ends the stream. These are initial operating parameters subject to live measurements.

## Verification results

| Check | Result |
| --- | --- |
| Release package suite | 22 tests passed. All 14 Stage 2 regressions and eight Stage 3 tests passed. |
| Source identity and scope | Fixtures exercised cuts, renames, reorder, simultaneous flags, blackout, active overlays, nested composition, unexpected builds, changed presets and malformed snapshots. Eligible inventory produced Program, Preview and Standby. Restricted samples carried unknown flags. |
| Connection lifecycle | Scripted drivers verified transient loss, automatic rebaseline, lease expiry during a blocked read, fencing of delayed callbacks, terminal access denial and an independent connection test. |
| Operator projection | An authenticated simulated operator received PROGRAM through the existing session protocol, then UNKNOWN when the vMix observation expired. |
| HTTP inspection | Three release-mode fetch-and-decode samples on loopback took 11, 6 and 4 ms. The inspector also refused a redirect and reported HTTP 403 and 503 correctly. |
| Continuous HTTP watch | The fixture server produced Program, blackout, Preview after reorder, HTTP 503, recovery to Program, then HTTP 403. The watcher invalidated, reconnected and stopped as expected. Across inspection and watch the server recorded exactly 12 GET requests to `/api/` with empty query strings. |

Run the checks from the project root:

```sh
swift test -c release
python3 scripts/check-vmix-http.py .build/release/tallycam-switcher
swift run tallycam-switcher replay Tests/SwitcherTests/Fixtures/main.xml Tests/SwitcherTests/Fixtures/synthetic-profile.json
```

## Live qualification record still required

On an authorised, licensed Windows installation, record the exact vMix build, edition, Windows version, Web Controller settings, show configuration and production network topology. First inspect inventory with the profile omitted. With the operator, confirm GUIDs against actual camera inputs, the main output route, overlay slot count, transition configuration and cuts-only operation. Create the venue-specific profile from those observations. The included profile is solely for fixture replay.

Compare TallyCam against the vMix indicators during cuts, static shots, reorder/rename, blackout, overlays, switcher restart and network interruption. Record source-to-display latency, maximum stale interval, reconnection time and evidence for each outcome with WAN disconnected. Audit downstream compositing separately before qualifying any claim about physical camera visibility. The current qualification record covers synthetic XML and synthetic loopback HTTP only.
