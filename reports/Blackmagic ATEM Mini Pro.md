# Blackmagic ATEM adapter

TallyCam uses a read-only macOS adapter for Blackmagic ATEM switchers. Choose **Blackmagic ATEM** in Switcher Manager, enter the switcher’s Ethernet IPv4 address, and select **Test connection and discover inputs**. Existing Mini Pro configurations load through the same adapter.

## Use

From the project root, check the local SDK installation and replay the four-input synthetic observation:

```sh
swift run tallycam-switcher atem-status
swift run tallycam-switcher atem-replay Tests/SwitcherTests/Fixtures/atem-mini-pro.json
```

For a physical unit, substitute its configured LAN IPv4 address for the documentation address below. Inspection reads one snapshot. Watch maintains a session and streams JSON updates until stopped.

```sh
swift run tallycam-switcher atem-inspect 192.0.2.10
swift run tallycam-switcher atem-watch 192.0.2.10
```

The reported model comes from the switcher. Firmware is displayed as unreported. Any model that the installed SDK can connect to and obtain fresh, stable external-input tally readings from can be used. If the SDK cannot read a flag, TallyCam preserves the discovered input and publishes only tally states supported by the available flags. Input IDs are the SDK's signed 64-bit IDs serialized as decimal strings, scoped to the configured switcher instance. Names can change without reassigning a camera.

## How it works

The [native bridge](../Sources/CATEMBridge/ATEM.mm) uses Blackmagic's installed discovery factory to connect to the explicit address. It registers a switcher callback and enumerates external inputs. For each input it reads the long name, input ID and SDK Program/Preview tally flags. Program takes priority when both flags are true. The profile describes the switcher's own per-input tally. Validate its meaning for keys, picture-in-picture and transitions on the intended show. [Blackmagic ATEM SDK manual, sections 2.3.1–2.3.6](https://documents.blackmagicdesign.com/DeveloperManuals/ATEMSDKManual.pdf?_v=1793775610000)

A dedicated serial queue handles blocking SDK calls. Each read requests timecode and waits up to 800 ms for a fresh timecode notification or a disconnect. This request reads status. It leaves the device clock and switching controls untouched. Two consecutive input scans must agree before tally is published. A change between scans preserves the latest inventory and marks all tally UNKNOWN until a stable scan. A failed SDK read discards the snapshot. The [Swift adapter](../Sources/ATEMAdapter/ATEMAdapter.swift) uses the existing connection supervisor for disconnect fencing, retry backoff and the 2 s source lease. The lease starts immediately before requesting fresh device evidence, after session establishment.

## Build and compatibility

The macOS C++ bridge includes the dispatch implementation and header from the locally installed Developer SDK. The default installation path is `/Applications/Blackmagic ATEM Switchers/Developer SDK/Mac OS X/include`. An alternate SDK include directory can be supplied with `-Xcxx -I -Xcxx /path/to/include` when building. A build without SDK headers retains fixture replay and reports `atemSDKUnavailable` for live use. Rebuild with the headers present to enable the live bridge. The installed runtime supplies the discovery factory at execution time.

The repository includes TallyCam's bridge and test data. SDK source files and the runtime bundle remain in the vendor installation. The local 9.7 dispatch source and header contain Blackmagic's license notice. Review the applicable vendor terms and signing requirements before packaging a release. The ATEM device link uses the vendor's transport. Encryption and peer authentication of that link are unverified. [Blackmagic developer downloads and documentation](https://www.blackmagicdesign.com/developer/products/atem/sdk-and-software)

## Verification

| Evidence | Result |
| --- | --- |
| Local SDK integration | The release package compiled and linked with the installed 9.7 headers and dispatch source. The runtime probe exercised discovery object creation and release without connecting to a device. |
| Synthetic input observations | Tests covered simultaneous flags, stable IDs across rename and reorder, removed inputs, malformed and duplicate IDs, unavailable flags, changing scans, and model detection using synthetic Mini Pro ISO, Television Studio and Constellation observations. |
| Session behavior | The common supervisor delivered PROGRAM from a fresh ATEM observation, UNKNOWN at lease expiry and no live baseline after disconnect. |
| Physical qualification | Pending. Record exact model, firmware, ATEM Software Control/runtime version, macOS architecture and network topology. Compare each HDMI input to multiview through cuts, keys, picture-in-picture and transitions. Verify static-shot freshness, cable removal, power cycle, reconnect and maximum time to UNKNOWN. Confirm timecode notifications on that firmware and measure cut-to-client latency with the production LAN offline from the internet. |
