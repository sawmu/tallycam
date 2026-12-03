# Switcher compatibility and tally correctness

**Stage 3 update.** The vMix 28 main-bus adapter now passes synthetic fixture and loopback HTTP checks. The Blackmagic Mini Pro adapter now builds against the installed SDK 9.7 and passes fixture tests. [ATEM verification](../../reports/Blackmagic%20ATEM%20Mini%20Pro.md). The matrix below records the original research baseline. Live product qualification is pending. [Stage 3 results](../../reports/Stage%203%20switcher%20verification.md)

## Which switchers expose usable observations?

### Takeaway

This Stage 1 matrix records documentation evidence as of 19 November 2026. Every row is untested with TallyCam. A document revision identifies a research baseline. A supported profile will identify the actual product, build or firmware, connection method, observed semantics and tested limitations.

### Cited Findings

| Candidate | Documented evidence | Integration decision, prerequisites and open checks |
|---|---|---|
| vMix 28 on Windows | The web API returns input numbers, GUID keys, titles, active and preview selections in its XML state. The TCP API supports XML requests and positional TALLY subscriptions. Events may arrive before the subscription acknowledgement. [v28 web API](https://www.vmix.com/help28/DeveloperAPI.html) · [v28 TCP API](https://www.vmix.com/help28/TCPAPI.html) | Proposed first adapter. Poll the documented read-only XML state over the production LAN. Resolve both bus numbers against the input keys from the **same response**. Label this profile “Main bus selection.” Downstream overlays, nested sources, secondary mixes and visibility during transitions require separate evidence. Obtain a licensed Windows installation, verify local API settings and offline operation, and record its exact edition/build. TallyCam distributes its own parser. The documented HTTP route carries plaintext. |
| Blackmagic Design ATEM Mini Pro | The model has Ethernet control. The ATEM SDK exposes input IDs and names, callbacks and per-input Program/Preview tally queries. The vendor lists SDK 11.0.1. [Model manual](https://documents.blackmagicdesign.com/UserManuals/ATEM_Mini_Manual.pdf) · [SDK manual](https://documents.blackmagicdesign.com/DeveloperManuals/ATEMSDKManual.pdf) · [Versioned SDK downloads](https://www.blackmagicdesign.com/uk/developer/products/atem/sdk-and-software) | First proposed physical profile. Use the macOS SDK through an isolated native bridge. Record firmware, SDK, driver/runtime and Mac architecture together. Verify per-input flags with keyers and transitions. Review the downloaded SDK agreement, redistribution, installation and signing before packaging. Wire confidentiality and peer authentication remain unverified. |
| Roland V-160HD | Roland documents third-party LAN/RS-232 queries, a four-digit LAN password and HDMI crosspoint tally retrieval. Roland distinguishes that readout from tally light output. [Roland control tips](https://support.roland.com/hc/en-us/articles/7816887053083-V-160HD-LAN-and-RS-232-Control-Tips) | Candidate for a read-only crosspoint profile. Verify PGM/PST combinations, zero on unassigned inputs, mode, cadence and channel mapping on the actual system-program build. Password entry alone establishes no encryption. Record firmware and third-party integration terms. |
| NewTek / Vizrt TriCaster TC1 | The Automation, Integration & Control Guide §8.2.3 gives a TC1 TCP example observing on-air state. [Vizrt guide](https://cms.vizrt.com/wp-content/uploads/2025/12/Automation-and-Integration-Guide.pdf) | Establish exact TC1 build, tally keys, initial snapshot, preview and M/E semantics, source inventory and licensed options. Keep preview uncertain until demonstrated. Restrict access to the vendor control endpoint. Confirm transport protection and terms separately. |
| Ross Carbonite Black Solo | Ross documents per-model UMD IDs and TSL 3.1 Ethernet TCP or UDP output. Tally 1 maps to preview and tally 2 maps to program. Its refresh setting changes per-address timing. [Ross configuration and mapping](https://help.rossvideo.com/carbonite-device/Topics/Devices/UMD/TSL.html) | Passive receiver with explicit Solo mapping and sender configuration. Validate initial coverage, tally definition and per-address refresh interval on exact firmware. Prefer TCP when available. Plain TSL fields provide no client authentication. TSL states its protocols are free to use. [TSL specification](https://tslproducts.com/wp-content/uploads/Manuals/Control/tsl-umd-protocol.pdf) |
| Panasonic AV-UHS500 | The manual describes TSL UMD v5-compatible tally and source IDs. The separate external-control specification describes a plug-in for bus/material access. The v1.70 release notes record yellow tally support. [Operating manual](https://eu.connect.panasonic.com/sites/default/files/media/2024-04/AV-UHS500%20Operating%20Manual_7.pdf) · [External I/F guide](https://eww.pass.panasonic.co.jp/pro-av/support/content/download/DEF/soft/lps/AV-UHS500_InterfaceGuide%28DVQP2369YA%29_E.pdf) · [1.70 firmware notes](https://eww.pass.panasonic.co.jp/pro-av/support/content/download/EN/ep2main/soft/uhs500/0170uhs500.htm) | Candidate passive v5 receiver. Verify tally-group colour mapping, IDs, transport, firmware and configured output. Amber requires confirmed meaning and director opt-in. Check availability and terms of any optional plug-in separately. |
| Sony XVS-G1 | Sony describes transfer of tally data to external devices on the Ctrl LAN and references serial tally configuration in the user guide. [Installation manual §1-9-6](https://pro.sony/support/res/manuals/H280/d0358c0dec7428175d56a4d0e5c68a22/H2801001M.pdf) | Hold pending permitted interface spec, model firmware, supported port/protocol, tally-box or gateway requirement, authentication and mapping. A wiring diagram alone cannot define a decoder. |
| RGBlink mini-pro | The manufacturer's FAQ links mini-pro OpenAPI v1.1 (2021-11-19). [RGBlink FAQ, item 4](https://www.rgblink.com/uppic/file/202406280924333705.pdf) | Obtain spec, permitted uses, supported product generation/firmware and read-only feedback details. Verify startup, PGM/PVW, source identifiers and transport security. Distinguish mini-pro generations in inventory. |
| YoloLiv YoloBox Ultra | YoloLiv documents app/web remote control. A third-party Companion module's own documentation describes program-source feedback through the Web Control interface. [YoloLiv guide, Q39](https://www.yololiv.com/user-guide-blog) · [Module author's documentation](https://github.com/Supergiovane/companion-module-yololiv-yoloboxultra) | Hold pending vendor-supported local read interface or permission, firmware, offline behavior, preview model and authentication. A community implementation establishes feasibility only. |
| OBS Studio with obs-websocket 5.x | OBS documents its built-in WebSocket server beginning with Studio 28 and recommends password authentication. Protocol 5.5.0 exposes scene inventory, program/preview scene requests and scene-change events. [OBS remote control guide](https://obsproject.com/kb/remote-control-guide) · [Versioned protocol](https://github.com/obsproject/obs-websocket/blob/5.5.0/docs/generated/protocol.md) · [Project license](https://raw.githubusercontent.com/obsproject/obs-websocket/5.5.0/LICENSE) | Candidate **scene** profile. Bind a supported scene identity to a camera only when that mapping is intentional. Studio Mode affects preview. Nested scenes, filters and multiple sources preclude general camera visibility inference. Pin both software builds and validate identity across renames and collection changes. Observe GPL obligations if incorporating project code. Ordinary local WebSocket auth supplies no transport encryption. |
| Other documented systems, TSL UMD v5 emitter | The published TSL spec describes display address, screen, labels and tally indications over UDP or framed streams. Versions 3.1 and 5 require distinct parsers. TSL lists no protocol usage charge. [TSL protocol](https://tslproducts.com/wp-content/uploads/Manuals/Control/tsl-umd-protocol.pdf) | Propose a manually configured read-only receiver per validated emitter model, firmware, screen/address mapping, tally semantics and refresh guarantee. No generic manufacturer support claim follows from decoding a packet. |

### Inferences

A production profile must declare whether its indication represents bus selection, a source's on-air contribution, or a configured UMD lamp. Show the scope next to the assigned switcher/input in the director UI. Label the camera view when it can otherwise mislead. For the initial vMix profile, constrain deployments to a validated primary-bus-only show setup. Qualify the configured output, direct camera inputs, permitted transitions and downstream routing at commissioning. If any element is outside the profile or cannot be established, keep its cameras UNKNOWN and show the reason. Readiness depends on validation with actual vMix and Windows plus any model-specific equipment required by the Apple release gate.

### Gaps

No tested product tuple, licensing review, physical asset inventory or latency sample was supplied. Source documentation alone cannot establish SDK redistribution, wire encryption or device compatibility. For each profile, record whether it uses independently written protocol code, an installed vendor runtime or distributed SDK artifacts, then record permissions for that choice. Keep vendor credentials on the Mac in a separate secret store. Use the configured switcher network interface or isolated production VLAN for legacy control traffic. The TallyCam TLS guarantee applies between TallyCam applications.

## What interface does an adapter implement?

### Takeaway

The Mac owns one actor per configured switcher, a stable instance UUID, an epoch per connection and a cancellable ordered event stream. Only normalized observations leave the adapter. Client requests cannot issue manufacturer control commands.

### Cited Findings

- Callback-based input tally and direct bus selection coexist in the ATEM SDK. [ATEM SDK manual, §§2.3.5–2.3.8](https://documents.blackmagicdesign.com/DeveloperManuals/ATEMSDKManual.pdf)
- Positional event timing and per-address refresh behavior differ among transports. [vMix event model](https://www.vmix.com/help28/TCPAPI.html) · [Ross device setup](https://help.rossvideo.com/carbonite-device/Topics/Devices/UMD/TSL.html)

### Inferences

| Operation or event | Proposed contract |
|---|---|
| Describe / test connection | Return model/protocol profile, capabilities, minimum verified tuple, observed model/build, observed rate, authentication requirement and security status. A bounded read-only test has its own lifetime and cannot disrupt an active session. |
| Connect / discover / baseline | Apply validated configuration, cancel prior tasks, start a new epoch and report connecting. Discover stable IDs/names or require an explicit manual mapping. Subscribe then obtain a coherent baseline, or emit a single complete polled sample. Publish readiness only after the expected inputs and flags have valid values. |
| Observation | Emit instance UUID, connection epoch, local monotonic observation time, increasing per-epoch sequence, capability/bus scope and either a complete input inventory plus flags or a delta with explicit changed fields. The key is (switcher UUID, opaque input ID). A name/position is display data. |
| Health / refresh | Declare poll, snapshot or ordered-event strategy and negotiated freshness evidence. A healthy stream may be quiet during a static shot. Use actual vendor round-trip or guaranteed refresh cadence to renew validity. For UDP require bounded periodic complete per-input refresh and recover missing values. A socket alone proves no tally freshness. |
| Error / disconnect | Report category (configuration, credential, unsupported tuple, timeout, corrupt data, source mapping, transport), stage, retryability and redacted diagnostic. Cancel tasks and close transport idempotently. Fail the affected switcher's epoch immediately. Supervisor retries transient failures with capped jitter and suspends invalid configuration or credentials pending correction. |
| Mock | Feed the exact contract scripted inventory, simultaneous flags, partial discovery, dropped/out-of-order updates, delayed callbacks, unplug and reboot from a deterministic clock. Use synthetic IDs and fixtures marked simulated. |

For vMix 28 propose a bounded one-request-at-a-time GET of the configured local API without a function parameter. Each valid whole XML response is the main-bus snapshot. Validate version, relevant input numbers, GUIDs and internal references before replacing state. Gate every snapshot before calculating any camera state. Require the tested build and show profile, configured main output, unambiguous source keys, explicitly inactive fade-to-black and empty overlay assignments for the primary-bus-only profile. A true fadeToBlack value, an active overlay, a missing required field or a detectable unqualified composition/mix/transition invalidates every affected tally immediately. Surface UNKNOWN with a specific reason such as “Fade to black active” or “Unsupported output composition.” Resume on a fresh complete eligible sample. Where XML cannot establish downstream routing or transition mode, require a qualified fixed show configuration and invalidate it on change. An unverifiable configuration stays UNKNOWN. [vMix XML state fields](https://www.vmix.com/help28/DeveloperAPI.html)

A TALLY push may later trigger a refresh if it improves latency under load. Never translate positional updates using an older GUID list. Use bounded response size and disable external entities. Measure latency vs host CPU before setting poll cadence.

### Gaps

Freshness and poll budgets require per-profile measurements. Confirm the XML response maintains internally consistent GUID/number relationships under live reordering. Treat inconsistent or uncertain samples as unavailable until the next complete sample. Firmware without reliable freshness proof cannot qualify for live production.

## How does the tally engine decide and verify what the operator sees?

### Takeaway

The server first establishes whether data is trustworthy, then evaluates known flags for the assigned input. A client independently invalidates its display when its own server connection fails.

### Cited Findings

- Primary and preview states can represent different things across products. A Roland query can describe crosspoint selection, an ATEM input can report contributed tally, and TSL addresses can carry configured indicators. [Roland control tips](https://support.roland.com/hc/en-us/articles/7816887053083-V-160HD-LAN-and-RS-232-Control-Tips) · [ATEM SDK](https://documents.blackmagicdesign.com/DeveloperManuals/ATEMSDKManual.pdf) · [TSL UMD](https://tslproducts.com/wp-content/uploads/Manuals/Control/tsl-umd-protocol.pdf)

### Inferences

| Condition, in evaluation order | Operator display |
|---|---|
| Messaging-only assignment | “Messaging only” with connection health and inbox |
| No authoritative snapshot, expired freshness, bad assignment, input absent, epoch mismatch or data gap | UNKNOWN with reason |
| Current program flag true | PROGRAM, including when preview is also true |
| Program unresolved | UNKNOWN |
| Program false, preview true | PREVIEW |
| Preview unresolved or unsupported | UNKNOWN with “Preview unavailable” for program-off inputs |
| Program and preview known false, configured valid amber indication active | AMBER with configured meaning |
| Program and preview known false, amber configured but stale, missing or unavailable | UNKNOWN with “Additional tally unavailable” |
| Program and preview known false, amber disabled or configured and positively known off | STANDBY |

On reassignment clear the previous value in the same state transaction as the new binding. Use a fresh observation for the new key or show UNKNOWN immediately. Clear old inventory on switcher replacement. A rediscovered name cannot silently rebind a removed source. One adapter failure invalidates its cameras while messaging and other adapters continue. On server loss, app resume, or session change, clear all client tally synchronously and require full synchronization. Reject queued callbacks from old connections and stale state revisions.

Proposed qualification record for each adapter:

1. Record exact hardware model, hardware revision, firmware or software build/edition, SDK or API revision, relevant options, OS/architecture, connection type, show file, security boundary and inspection date.
2. With an authorized operator, compare camera and input IDs, names and visible flags against the manufacturer's multiview, selection indicators or verified on-air contribution as defined by the profile. Include cuts, dissolves, keyers, PIP, simultaneous flags, input rename/reorder/removal, multiple instances with overlapping input numbers and configuration replacement. Record unsupported modes explicitly.
3. Measure latency and loss/recovery on the production LAN with WAN disconnected. Unplug and reconnect one switcher, restart vendor software, sleep the Mac and interrupt client Wi-Fi. Record maximum stale interval, rebaseline behavior and evidence that other cameras continue. Exercise a quiet static shot to distinguish silence from failure.
4. Keep simulated adapter traces, real switcher software runs and physical hardware qualification as separate results. Emit a compatibility claim only for the observed tuple and capability subset. Record test operator, timestamps, expected vs actual outcome, trace IDs and failures with their disposition.

### Gaps

Proposed verification remains unexecuted. Vendor manuals alone do not establish bounded latency, stable IDs across preset changes or correct tally when the video signal is composited downstream.
