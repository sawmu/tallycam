# TallyCam wire protocol v1

Use the [Draft 2020-12 schema](schema.json) for packet structure, the rules below for transport and state, and the [fixtures](fixtures/) for observable behavior. The same files are the conformance input for future Kotlin work. This version covers the Stage 2 session model. Manufacturer protocols stay outside this interface.

## Framing and validation

Use one UTF-8 JSON text message per WebSocket message, path `/v1`, negotiated subprotocol `tallycam.v1`, TLS 1.3 and a pinned local CA with the host-ID DNS SAN. Disable compression and early data. Reject binary frames. Validate a complete reassembled message before dispatch. The maximum frame size is 65,536 bytes. Root depth is zero and values at depth greater than 16 are rejected. Reject duplicate decoded object keys, trailing data, unrecognised fields and unknown message types. Integers use unsigned decimal tokens without fractions or exponents and are limited to 2⁵³−1. Identifiers are lowercase UUID strings. Timestamps use UTC dates with exactly three fractional digits and a trailing Z. Talkback text is limited to 2,048 UTF-8 bytes. These lexical and byte limits supplement JSON Schema.

Every envelope includes `v`, `type`, `id`, `senderId`, `sessionId`, `epochId`, `ts` and `payload`. The schema's root alternatives give the allowed direction in `x-direction`. The scope IDs are both null for pairing/authentication, both populated on an active session, and can be null on an error. The request ID correlates results, errors and handshake replies. The sender on a session command must match the identity bound to the connection. Wall-clock timestamps carry display information. Stream sequence, epoch and resource version govern ordering.

## Session lifecycle

1. A local administrator creates a two-minute, single-use invitation scoped to the intended role. Transfer the 16-byte random secret, invitation ID, host identity and trust pin through a trusted channel. Before sending a claim, the client verifies the Mac's TLS identity against the supplied CA pin and stable host name. The test corpus contains synthetic secrets only.
2. Send `pair.claim` with device ID in the envelope and a 32-byte random enrollment credential. Both secret fields use lowercase hexadecimal. `pair.accepted` confirms the assigned role. After a lost acceptance, try normal authentication with the original credential. The reference host stores verifiers and limits failed attempts per peer and across the listener.
3. Send `auth.open` on each new connection. `auth.ok` supplies the permitted modes, effective mode, session, epoch and lease. Require the response host ID to match the envelope and effective mode to be granted. An Operator sees its assigned camera, own device and relevant delivery results. A Director sees the session inventory. Local invitation, role and revocation controls belong to the host. A new binding supersedes the previous socket for the device.
4. Send `sync.request`. A new stream starts at sequence zero. Stage each ordered `snapshot.page` between matching begin/end frames. Check snapshot ID, stream ID, page count, zero-based index and unique entity keys. Swap the entire projection only after completion. A new baseline clears the previous live tally immediately.
5. Each `state.delta` carries a whole set of upserts and deletes. Identify records by (kind, id). Apply atomically when stream and previous sequence match and the new sequence increments by one. Reject repeated keys within one delta. Ignore previously applied sequences from the same stream. A gap, malformed frame, expired lease or interrupted snapshot invalidates live state. Resnapshot on the next eligible connection/poll. Changes outside the peer's projection consume no sequence numbers.
6. Echo the nonce in `heartbeat.pong`. Proposed defaults exercised here are 1 s between heartbeats, a 3 s peer lease and a 3 s idle timeout between snapshot pages. A new host process restores its logical session but uses a fresh epoch and empty switcher observations. Use jitter up to the lesser of 30 s and 500 ms × 2^attempt for transient reconnects. Reset the backoff after 10 s healthy. Trust, credentials, revocation and permission failures require correction.

## Resource changes and tally

`resource.write` uses a kind-specific complete fields object for create/update. Delete omits fields. A create expects version zero on an unused ID. Update/delete must match the current version. The simulator retains tombstones for deleted identities. To unassign and later reassign a device, update its assignment with a null camera ID. Camera deletion clears dependent assignments and removes group membership. An unavailable switcher leaves the camera's source explicitly unresolved.

A source is the pair (switcherId, inputId). Each mock switcher starts a new generation on connect, accepts ordered complete input samples and tracks its own observation age. A sequence gap, disconnect or overdue sample makes its tally UNKNOWN. A stale callback from the previous generation cannot restore it. Program dominates Preview. Positive Program remains usable with unknown Preview. Known-off Program and Preview are necessary for Standby or a configured Amber. Missing evidence for a higher-priority state yields UNKNOWN. A messaging-only camera carries no source. The mock's 2 s freshness deadline is a test parameter. A physical adapter must establish its own evidence and timing.

## Talkback and replay

`talk.send` selects cameras, a group, all cameras or explicit devices. Provide text or a preset ID. The Mac resolves recipients and text once, including eligible offline devices, and records each recipient independently. A reply references its parent and routes to the authorised originating director. A device that loses its camera assignment before delivery loses its pending camera-scoped offer. Newly enrolled devices never inherit an earlier audience.

Sent records acceptance. Delivered follows an inbox write. Seen requires foreground presentation and Acknowledged requires an explicit user action. A higher receipt implies preceding positive states. Receiving a duplicate offer requeues the highest receipt without creating another inbox entry. Failed records expiry, exhaustion or loss of route. A late positive receipt can update the positive state of a still-authorised recipient while preserving the prior failure reason.

Reuse the envelope ID on a command retry and the message ID on all deliveries of the same instruction. Authorise before reading a replay result. A conflicting payload with a reused ID yields conflict. Recovery keeps command fingerprints, delivery attempts and receipt work. The simulator uses a maximum of five offers, a 24 h delivery horizon shortened by an optional TTL, and seven days of message body retention. Its test clock drives deadlines. Offline time alone consumes no offer attempts. A pull returns at most eight due offers. Body purge preserves deduplication tombstones for the current session.

## Error handling and conformance

| Error | Action |
| --- | --- |
| invalid, unsupportedVersion | Reject invalid input or negotiate a supported major version on a new connection. |
| unauthenticated, forbidden, revoked | Stop the refused operation. Rebind with authorised credentials or obtain a new grant. |
| noSession, staleEpoch | Discard live state. Obtain current session and epoch before a new request. |
| conflict | Reload the resource or correct an ID collision. |
| noRecipients, expired | Finish the operation with the reported outcome. |
| unavailable, rateLimited | Retry with bounded backoff. Honour an optional retryAfterMs. |

Only unavailable and rateLimited set the wire error's retryable flag. Rebinding to a new epoch is a new session operation. Malformed frames without a reliable correlation ID are rejected before command dispatch.

[Frame vectors](fixtures/frames.json) provide origin, frame or raw text, and expected result. `schemaValid` identifies cases where direction, UTF-8 byte length or a field relationship adds a stricter rule. [Tally vectors](fixtures/tally-transcript.json) drive one input with a virtual millisecond clock. [Snapshot vectors](fixtures/sync-transcript.json) supply server payloads for an already authenticated session and record the expected tally and error after every step. Bind the dynamic sender, session and epoch when replaying. Compare decoded values and resulting state across runtimes.

## Mac session closure

Ending a production closes outstanding sent deliveries with the failure reason `sessionClosed`. A resumed production keeps its session ID and assigns a fresh epoch. On the Mac, both operations require local administrator access.
