# Stage 5 · iPhone Operator

The iPhone app runs on iOS 17 and later and joins the Stage 4 Mac Director as an operator. The phone and the simulator share the snapshot, sequence, lease, inbox and receipt implementation. The phone uses Network.framework with TLS 1.3, verifies the invitation's CA fingerprint and evaluates the host certificate against the pinned CA and host-ID DNS name. Bonjour discovery and manual entry select the network route. The invitation or saved pairing supplies trust.

The app stores the device credential in a device-only Keychain item. It commits message bodies, pending receipts and reply IDs to a protected file before sending delivery evidence. Suspension clears live tally. Reconnection requires authentication and a complete snapshot before tally returns.

## Verification

- The release Swift suite exercised existing protocol and adapter fixtures and the new operator transport. An independent client instance restored its inbox, and revocation returned its tally to UNKNOWN.
- An iPhone 18 Pro simulator on iOS 27 connected over a pinned WebSocket to a temporary Mac Director using a synthetic four-input switcher. The test used an isolated iOS Keychain account, received its assigned camera and cue, acknowledged the cue, sent a custom reply and reconnected with its acknowledgement intact. The Mac independently checked the reply text and recipient acknowledgement.
- The simulator UI test exercised portrait, landscape, full-screen tally and the pairing form. A generic iOS Release build checked compilation for physical-device architecture with code signing disabled.
- Physical QR scanning, Bonjour discovery across a venue LAN, Local Network permission denial, device locking, Wi-Fi interruption and physical switcher evidence remain field checks. The simulator trial used a trusted invitation and a loopback endpoint.

## Repeat on a Mac

Choose an installed iPhone simulator UUID from `xcrun simctl list devices available`. From the project directory run the following with that UUID.

```sh
export TALLYCAM_STAGE5_SIMULATOR="your-iphone-simulator-uuid"
swift test -c release
xcodebuild -project TallyCam.xcodeproj -scheme 'TallyCam Operator' \
  -destination "id=$TALLYCAM_STAGE5_SIMULATOR" -parallel-testing-enabled NO \
  -only-testing:OperatorUITests test
```

The optional simulator integration test runs a temporary Director on loopback and removes its database and invitation after the trial. Its Xcode log goes to `.build/iphone-simulator-trial.log`. Running the Swift suite without the simulator variable skips that integration test.
