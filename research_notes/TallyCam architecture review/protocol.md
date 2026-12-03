# TallyCam v1 wire, trust and delivery design

Stage 1 proposal for review, 19 November 2026. Values below are proposed interoperability defaults and test inputs. They have no measured performance or device-compatibility status.

## How does a device discover, pair with and authenticate to a Mac?

### Takeaway

Each installation trusts one explicitly identified Mac per pairing. A director with host administrator access displays a short-lived invitation on the Mac. The invited device authenticates the Mac before sending any secret. The Mac grants roles, resolves the sender identity and enforces permissions on every operation.

### Cited Findings

- DNS-SD describes discovery metadata and endpoint lookup. Android NSD implements DNS-SD. [RFC 6763](https://www.rfc-editor.org/rfc/rfc6763.html) · [Android NSD](https://developer.android.com/develop/connectivity/wifi/use-nsd)
- TLS 1.3 authenticates the handshake and protects application traffic. Its early data has replay risks. TLS service identity validation compares a trusted reference identity to the certificate. [RFC 8446, sections 2 and 8](https://www.rfc-editor.org/rfc/rfc8446.html) · [RFC 9525, sections 3 and 6](https://www.rfc-editor.org/rfc/rfc9525.html)
- Apple Keychain stores protected items. Android Keystore holds cryptographic keys and can restrict key use. [Apple Keychain](https://developer.apple.com/documentation/security/keychain-services) · [Android Keystore](https://developer.android.com/privacy-and-security/keystore)

### Inferences

**Endpoint and identity.** Advertise the selected LAN listener as `_tallycam._tcp.local.` with an instance label and TXT `major=1`. Discovery, a QR address hint and manual host/IP plus port all select a route. Host identity comes from the trusted invitation or saved pairing. Support IPv4, IPv6 and changing DHCP addresses. The Mac generates a random persistent UUID `hostId`, a dedicated local CA and a TLS server leaf whose DNS SAN is `<hostId>.tallycam.invalid`. A custom evaluator uses that stable reference name regardless of dialled IP. Validation uses the dedicated, application-scoped anchor exclusively. Require serverAuth, validity interval, chain signatures, SAN and TLS proof of possession. Set TLS 1.3 minimum, disable 0-RTT and disable protocol downgrade. No Internet CA lookup, public server name, OS-wide root installation or credential in a URL. Serve the public CA certificate in the TLS chain or supply its DER in the invitation. Configure the Mac listener only on selected production LAN interfaces. An OS permission denial or policy-blocked VLAN yields a visible diagnostic and UNKNOWN.

**Invitation and credential lifecycle.**

1. Mac administrator unlocks pairing locally. Generate a 128-bit random one-use secret, invitation UUID, 2-minute expiry and intended least-privilege role. Display a QR containing version, hostId, address hint, SHA-256 of CA certificate DER, invitation ID and secret. Manual route supports previously paired clients. First-time manual pairing can import the same invitation from a trusted offline transfer. Short unverified numeric codes are outside v1.
2. Device verifies the CA fingerprint from the invitation, constructs the private trust chain and completes pinned TLS before sending pairing data. Generate a stable random device UUID and a unique 256-bit random bearer credential for this host in secure storage before the attempt. Send `pair.claim{inviteId,inviteSecret,deviceName,credential}`. Pairing is permitted only on the trusted TLS channel. Rate-limit per endpoint and globally, hash secrets at rest, use constant-time verifier comparisons and exclude credentials from diagnostics or backup.
3. In one transaction consume the unexpired invite and store host-scoped device ID, credential verifier, role, active status and audit event. Never take a role or assignment from a claim. Reject existing device IDs with a different credential. Mac sends `pair.accepted{hostId,role}`. If the result is lost, attempt normal authentication with the already stored credential. Another claim cannot consume the invitation twice.
4. On each new connection send `auth.open{credential,requestedMode}` inside pinned TLS. Authenticate the envelope sender against the stored verifier. Bind this connection to that identity, current role, allowed session and effective mode. One current stream per pairing/device simplifies phone/tablet foreground handoff. Atomically supersede and fence any old connection before accepting mutations on the new one. Invalid credentials receive a generic error. Operators can reconnect after a role downgrade in the allowed mode.
5. Store Apple credentials and host CA/TLS keys in non-synchronizing, device-local Keychain items accessible while the production process is active. On Android, encrypt the token using a Keystore-backed AES key, store ciphertext in application-private storage and exclude it from backup. Protect the Mac's database and exports with OS account permissions. Revoke by invalidating the verifier, terminating all sockets for that device, denying queued work and updating outstanding receipts. Re-enrollment requires local authorization and a fresh secret. Garbage collect expired invites. A renewed server leaf chains to the same pinned CA. Replacing/loss of the host CA, a lost credential or device reset requires a new trusted invitation. Pinned TLS failures halt credential submission and automatic fallback.

**Authority matrix.**

| Principal | Reads | Mutations |
|---|---|---|
| Local Server Administrator | All production configuration, audit and diagnostic records | Start/stop/recover session, create invitations, set role, revoke, manage trust/retention and everything a Director can do |
| Authorised Director | Full current camera/input/device inventory and operational history within granted session | Configure camera/group/source and device-to-camera assignments, approved switcher connections, presets, addressed talkback and replies. Optional sensitive grants are checked server-side |
| Operator | Own device, assigned camera/source, bounded addressed messages and delivery result of own replies | Own receipts, quick/custom replies to the authorised director conversation and mode requests within grant |
| Unpaired device | Pairing response or generic error | Submit one active invite. No production subscription |

The Mac always coordinates production. A device's requested UI mode can narrow its authorised view. A Director acting as an Operator receives the operator projection. Narrowed mode alters neither permanent pairing nor grants. On reassignment or grant change re-evaluate audiences, fence old streams, remove old projected content and resnapshot. Audits include actor, action, target, outcome, server time and correlation ID. Redact content, raw frames, invite and token material. A manufacturer's LAN credentials belong in a separate Mac keychain namespace. Some switcher links may have no authentication or encryption. TallyCam TLS terminates at the Mac.

### Gaps

Prove private-anchor-only trust and independent route/SAN handling over Network.framework and the selected Android WebSocket engine on physical devices, with no internet or local DNS server. Verify offline renewal, QR usability, Keychain access while locked/sleeping, backup exclusion, removal of keys, certificate clock errors, dropped enrollment response and revocation during an in-flight command. The invitation display is a physical trust boundary. A copied unused invite can confer its encoded grant until consumed or expired.

## How do clients obtain a coherent current view?

### Takeaway

Connect over WSS and apply an authorised snapshot atomically before rendering any live state. Each connected projection advances its own contiguous sequence. A separate persistent resource version guards concurrent edits.

### Cited Findings

- WebSocket provides ordered message framing over TCP and application subprotocol negotiation. JSON defines a portable encoding. Duplicate JSON member names lead to inconsistent parser behaviour. [RFC 6455](https://www.rfc-editor.org/rfc/rfc6455.html) · [RFC 8259, sections 4 and 8](https://www.rfc-editor.org/rfc/rfc8259.html)
- RFC 3339 specifies the Internet timestamp profile. JSON Schema Draft 2020-12 provides a vocabulary for structural validation. [RFC 3339](https://www.rfc-editor.org/rfc/rfc3339.html) · [JSON Schema 2020-12](https://json-schema.org/draft/2020-12)

### Inferences

**Envelope.** Use path `/v1`, WebSocket subprotocol `tallycam.v1`, one UTF-8 JSON object per text message. Both sides require the negotiated subprotocol. Mandatory keys are `v` (integer 1), `type`, `id` (UUID), `sessionId`, `epochId`, `senderId` (device UUID or Mac host UUID), `ts` (UTC RFC 3339 milliseconds), and `payload` (object). Session and epoch are JSON null during pairing/authentication, then must match the binding. Use lower-case canonical UUID strings, exact case for enum tokens, booleans, string vendor input IDs and JSON integers from 0 to 2^53−1 for counters. Reject duplicate keys, out-of-range numbers, wrong types, binary frames, inconsistent sender/scope and unknown actions before dispatch. Ignore additive optional fields only where the schema permits them. A breaking change requires a new major subprotocol. Negotiate optional features through auth response. No compressed frames in v1. Proposed limits are 64 KiB per reassembled message, depth 16 and 2 KiB UTF-8 per talkback body. Store plain text and render as text. Bound outstanding requests/bytes per connection and return retryable overload with a delay when possible. Page bulk data.

**Payload catalogue.** “Request ID” below refers to the request envelope's `id`. Every command gets one correlated `command.result` or `error`. Duplicate commands return their stored result under the same identity/session. Look up a replay only after authorisation, and require a matching type and decoded payload. Keep the deduplication key independent of connection epoch for durable commands.

| Type and direction | Required semantics and payload |
|---|---|
| pair.claim → / pair.accepted ← | Invite and credential exchange above. Null session/epoch. Acceptance correlates via requestId |
| auth.open → / auth.ok ← | Credential, requestedMode. Reply has requestId, hostId, allowedModes, effectiveMode, features, active session/epoch or idle state, heartbeat and lease milliseconds. Session transition closes subscription and requires rebind |
| heartbeat.ping ↔ / heartbeat.pong ↔ | Echo opaque nonce on same socket. Each side measures own monotonic round trip and age. Close on missing matching pong within lease. Heartbeats do not refresh switcher evidence |
| sync.request → | Client asks for a full projection. Authorise, allocate new streamId and snapshot at a single committed state boundary |
| snapshot.begin / snapshot.page / snapshot.end ← | streamId, immutable snapshotId, totalPages; zero-based ordered pages containing entity records, then end with same IDs and count. Baseline seq=0. Stage then swap after complete validation. Abort and clear staged data on disconnect, duplicate/missing page, wrong projection or timeout |
| state.delta ← | streamId, prevSeq, seq, upserts (whole projected records) and deletes (kind, id). Apply atomically when prevSeq matches applied sequence and seq=prevSeq+1. Records include camera-state, assignment, switcher-health, devices and receipt changes visible to this subscriber |
| resource.write → | Kind, resourceId, operation=create/update/delete, expectedVersion, proposed fields. Covers camera/group, device assignment, switcher and preset edits. Server validates role/foreign keys, applies CAS and returns new resourceVersion. Create expects 0. Conflict prompts reload |
| talk.send / talk.reply → | Stable messageId, target selector or parentMessageId, text or presetId, optional ttlSeconds. Retrying preserves resolved content and recipients; see below |
| talk.offer ← / talk.receipt → | Immutable messageId, body, sender, conversation context, expiry or null on offer; receipt carries messageId, state. Bound identity supplies recipient. Redelivery can use fresh frame ID with same messageId |
| command.result / error ← | requestId, and result fields or code, retryable and optional retryAfterMs. Codes include invalid, unauthenticated, forbidden, revoked, unsupportedVersion, noSession, staleEpoch, conflict, noRecipients, expired, rateLimited and unavailable. Never echo credentials or raw payloads |

Example server delta. Complete projected camera-state records carry stable assignment and current state. The camera configuration record supplies its display name.

```json
{
  "v": 1,
  "type": "state.delta",
  "id": "356e1e46-67ad-48e0-a117-ce458ab3a55d",
  "sessionId": "105d34a6-4750-43ee-82e2-365b9d60feaa",
  "epochId": "b8b457de-6768-42d4-b6bb-5c61e0216073",
  "senderId": "09cd6bf8-463a-4ac9-a8d4-9fc7a1d131a0",
  "ts": "2026-11-19T01:02:03.000Z",
  "payload": {
    "streamId": "6eb3490a-bcba-40d0-8757-3ad2f93322d6",
    "prevSeq": 17, "seq": 18,
    "upserts": [{
      "kind": "cameraState",
      "id": "e39b2f97-a306-4ff7-a25c-9fa091e486db",
      "switcherId": "b57b5c3c-f27e-48d1-a2e5-517bfbd7c99e",
      "inputId": "1", "state": "program", "reason": "freshSource"
    }],
    "deletes": []
  }
}
```

**Ordering and failure.** Store hostId and logical sessionId durably. Create a new epochId on each recovery/resumption of a session and on host restart. An intentional new production receives a new sessionId. Each connection gets a new streamId. A snapshot baseline, together with a bounded queue of subsequent projected deltas, must be captured under the same ordering authority. Publish queued deltas after snapshot.end. If the queue overflows or projected permissions change, abandon this stream, reconnect and take a new snapshot. Changes invisible to an Operator consume no sequence numbers on that stream. Config CAS versions remain durable across process restart. Clock timestamps never establish causal order. Do not reuse a replay window across identities, streams or sessions. A client receiving a duplicate already-applied seq ignores it; a gap, unexpected epoch or malformed delta yields UNKNOWN and a fresh snapshot. Drop frames from superseded connections. Validate commands against current role, assignment, epoch and persisted resource version at commit.

**Leases and reconnect.** Initially propose a 1 s application heartbeat and 3 s peer lease. Independently maintain monotonic, model-specific source freshness deadlines on the Mac, using active adapter health/state evidence suitable for that protocol. Idle cameras can remain live across many heartbeats only while the adapter can establish trustworthy source state. Emit UNKNOWN immediately for explicit link failure, invalid assignment or overdue source. Client renders UNKNOWN on socket loss, lease timeout, local network suspension, foreground resume without fresh sync, or invalid stream. Limit queueing so heartbeat replies cannot overtake an undrained backlog of stale state. Abort/re-snapshot slow peers. Use full-jitter reconnect backoff sampled between 0 and min(30 s, 0.5 s × 2^attempt), reset after 10 s healthy. Stop retrying on revocation, permission denial, pin mismatch and unsupported version until corrected. Diagnostics show connection phase, last peer pong age/RTT, last source confirmation age, epoch, resync reason and adapter errors; one-way latency requires separate instrumentation.

### Gaps

Stage 2 must freeze direction-specific payload JSON Schemas, page/entity variants, field limits, error fixtures and retryable code mapping. Measure worst-case snapshot time, write/heartbeat queue saturation and false UNKNOWN rate on busy Wi-Fi. Validate bounded buffers without fixed limits on logical camera/device count.

## How do Talkback messages survive retries and restarts?

### Takeaway

Resolve an audience once into durable per-device delivery records. A director's send succeeds when the Mac commits the message and delivery rows. An operator's app persists the received message before reporting delivery, then reports display and explicit acknowledgement separately.

### Cited Findings

- SQLite supports atomic transactions across multiple database updates, including process or power failure using appropriate durability configuration. [SQLite transactional guarantees](https://www.sqlite.org/transactional.html)

### Inferences

**Domain and routing.** Durable keys are (sessionId, senderDeviceId, messageId) for submission deduplication and (sessionId, messageId, recipientDeviceId) for delivery, with uniqueness of messageId per session. Reject conflicting reuse of an ID. Selectors are a nonempty camera-ID set (single or selected), a group ID, all cameras, or explicitly addressed enrolled messaging-only device IDs. The UI labels any additional messaging-only audience separately. Resolve selected camera/group memberships and active device bindings inside the submission transaction. Include eligible **offline** enrolled recipients. Deduplicate overlapping targets. Zero resolved devices raises noRecipients. Devices joining or moving into a camera later do not inherit earlier sends. If a device loses its intended assignment/grant before receiving a camera-scoped message, suppress pending offers, record failure reason and clear scoped views on next bind. A message directed to the device itself remains device-addressed. Replies reference the original message and are authorised for its recipients, with quick replies expanded to immutable text on the server. Route to the originating authorised director (including the Mac console as a durable recipient identity). Reject if the recipient director no longer has access. Treat replies as independently tracked messages. Session closure seals the outbox. No messages cross into the next production.

**State transitions.**

| Per recipient | Evidence and action |
|---|---|
| Sent | Server commits validated content, server acceptance time, optional server-calculated expiresAt, sender, selector, immutable list of recipient rows and outbox before success response |
| Delivered | Target app atomically inserts the unique message in local inbox and queues its receipt. Device can resend receipt on reconnect. A write to a socket gives no delivery credit |
| Seen | Message was visibly presented in the signed-in recipient's foreground Talkback view. Background receipt and notification alone count as Delivered |
| Acknowledged | User explicitly taps acknowledge. Acknowledgement implies Seen and Delivered, never vice versa. Quick/custom reply is a separate action |
| Failed | Undelivered recipient row reached expiry, exhausted retry horizon, was revoked, lost route, or session closed. Preserve machine-readable reason and previous positive milestones |

Store immutable per-device timestamps on the server when observing each milestone. A higher receipt implies earlier milestones if their receipts were lost, flagged as inferred. Duplicate and late lower receipts are no-ops. Maintain both transport outcome and positive receipt evidence so the UI can show, for example, “Delivered, receipt arrived after timeout.” An authenticated late positive receipt can repair an uncertain retry-exhausted outcome, while expiry/revocation/session close prevent new offers. If a receipt arrives after expiry, record late evidence without proving it was seen before expiry. Keep successful delivered/seen rows at their highest level even if an optional acknowledgement never arrives. Sender dashboards aggregate counts and allow per-device drill-down, including several devices on the same camera.

**Retries and retention (proposed defaults).** Persist sender pending commands and reuse the same envelope ID/messageId and immutable payload until success or terminal response. Rebind only epoch and timestamp after reconnecting to the same logical session. Try at most 5 actual offers per recipient with jittered delay windows based on 1/2/4/8/16 s and a 1 s minimum wait for a receipt after each attempt; count an attempted socket offer, not time spent offline. Apply a 24 h delivery horizon if no shorter TTL is supplied. Use the server clock for expiry and a monotonic clock for live retry intervals, recheck deadlines on restart and fail closed on uncertain clock rollback. Expiry stops new presentation or retries. Sync expiry against server time on resume and suppress expired items in the live queue. Client deduplicates a redelivery by messageId and resends the highest receipt. Persist attempt count/next due with the outbox before attempting I/O, allowing crash recovery without resetting budgets. Recovery can consume an attempt whose outcome is unknown. Rate-limit retries across the fleet. Queue pending receipts durably; race old receipts against recipient identity and the correct logical session.

Propose 7 days of message bodies/history by default with a configurable duration, bounded by the production's retention policy. Keep compact ID/result tombstones through session closure plus the maximum retry horizon. During an open session retain tombstones even if message bodies have been purged. Background expiry deletes bodies and quoted text in exports/logs according to policy. On clients, purge to the same age limit, drop removed-scope material when learning of a permission change and keep lightweight dedup markers through the allowed retry horizon. Retrying a purged command must return its recorded terminal result without recreating content. New commands to a closed/noncurrent session are refused.

**Stage 2 verification contract.** Version a common corpus of positive and negative frames plus deterministic transcripts and expected final server/client states. Schema validation covers preauth nulls vs bound scope, field types, numeric limits, exact enums, typed payload discrimination, nested duplicates, UTF-8 byte lengths and UTC millisecond timestamps. Swift runs the simulator corpus first. Kotlin consumes exactly those fixtures after the Apple gate. Compare parsed values and final states across both languages, ignoring JSON member order. Include a duplicate send concurrent with group edits, multiple devices on the same camera, offline send then device join, mid-send revocation, receipt reorder, expired inbound duplicate, two directors writing one resource, commit then lost ack, host restart with old epoch, drop during snapshot and role-filtered sequence with invisible events. Inject time through fake clocks, fixed jitter and controlled adapter/link faults. For each load target (8/16/32/64 devices), record environment, duration, traffic, event-to-render latency distribution, stale-state duration, dedup errors, dropped/recovered streams, CPU and memory. Stage 2 runs establish simulator evidence only.

### Gaps

Test the exact foreground visibility policy and copy with operators. Agree retry horizon, body retention, disclosure to multiple directors, reassignment treatment and lease deadlines at review. Validate network/storage defaults and operational thresholds before publishing capacity. Explicit revocation ends future access; data already delivered to an offline device can persist until its retention timer or reconnection.
