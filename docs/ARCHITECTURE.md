# RAABTA — Architecture

## 1. Overall system

```
 ┌──────────── Phone A ────────────┐                     ┌──────────── Phone B ────────────┐
 │ Flutter UI (features/*)         │                     │                                 │
 │   ▲ Riverpod providers (state/) │                     │                                 │
 │ RaabtaSession                   │                     │                                 │
 │   Outbox ─► TransferEngine ◄─────── WebRTC DataChannel (DTLS, ordered, reliable) ───────►│
 │   CallService ◄──────────────────── WebRTC media (DTLS-SRTP) ───────────────────────────►│
 │   PeerManager / SignalingService│                     │                                 │
 │   SQLite (sqflite) + media files│                     │   SQLite + media files          │
 └───────────────┬─────────────────┘                     └───────────────┬─────────────────┘
                 │  signed SDP/ICE, presence, directory (no message content)                │
                 ▼                                                                          ▼
        ┌──────────────────────── Firebase ────────────────────────┐
        │ Auth (email/password)   Realtime DB: members, status,     │
        │                          signals, groups, wake, tokens    │
        │ Cloud Function (optional) wake → FCM push (no content)    │
        └───────────────────────────────────────────────────────────┘
        STUN (public)  /  TURN (yours, optional) — relay only sees ciphertext
```

## 2. Folder structure

```
lib/
  main.dart, app.dart            bootstrap, auth gate
  core/                          config (ICE, limits), theme, ids, formatting
  data/
    db/app_database.dart         schema + ordered migrations (v1, v2)
    models/models.dart           Message, MediaInfo, Chat, UserProfile, Transfer
    repositories/                users, chats, messages, transfers, settings
  services/
    firebase/                    auth, presence, directory, signaling, push
    security/                    Ed25519 identity, signal canonicalisation, replay guard
    rtc/                         PeerManager (DataChannels), CallService (A/V)
    transfer/                    protocol, TransferEngine, Outbox
    platform/media_store.dart    local media dirs, hashing, free-space channel
  state/                         RaabtaSession (wiring), Riverpod providers
  features/                      splash, auth, home, chat, call, contacts,
                                 groups, settings, storage, media
  widgets/common.dart
test/                            protocol, security, database, transfer engine
firebase/                        database.rules.json, functions/, firebase.json
tool/setup_android.dart          patches generated Android project
```

Layering: widgets never touch SQLite/Firebase directly — they go through
`RaabtaSession` services and repository streams.

## 3. Packages

| Package | Why |
|---|---|
| firebase_core / firebase_auth | identity |
| firebase_database | presence, signaling, directory, groups (small JSON only) |
| firebase_messaging | FCM token + foreground pushes |
| flutter_webrtc | DataChannels + audio/video |
| sqflite, path, path_provider | local DB + app-private folders |
| flutter_riverpod | state + DI |
| uuid, crypto, mime | message ids, SHA-256 streaming, MIME types |
| cryptography | Ed25519 (reviewed implementation) |
| flutter_secure_storage | private key in Android Keystore-backed storage |
| file_picker, image_picker | pick documents / photos / videos |
| record, just_audio | voice notes record + play |
| open_filex | open video/PDF in system apps |
| permission_handler | mic/camera/notification permissions |
| connectivity_plus | reconnect after network change |
| sqflite_common_ffi (dev) | run DB tests on desktop |

Not used on purpose: Firebase Storage, Firestore (no persistent server data needed),
WorkManager / foreground services (see §8).

## 4. Firebase data model (Realtime Database)

| Path | Who writes | Who reads | Content |
|---|---|---|---|
| `invites/{code}/usedBy` | redeeming user, once | nobody | uid |
| `members/{uid}` | that user | members | name, invite, signPub, joinedAt |
| `status/{uid}` | that user | members | online/offline, lastChanged |
| `signals/{to}/{id}` | any member (from = self) | recipient (then deletes) | type, body (SDP/ICE JSON), ts, nonce, Ed25519 sig |
| `groups/{gid}` | creator / members | members | name, createdBy, members |
| `userGroups/{uid}/{gid}` | group members | that user | true |
| `wake/{to}/{id}` | members | Cloud Function only | from, kind, ts |
| `tokens/{uid}` | that user | Cloud Function only | FCM token |

Rules: [`firebase/database.rules.json`](../firebase/database.rules.json) —
default deny, membership required everywhere, schema validated, signal
timestamps must be within ±2 min of server time.

## 5. WebRTC & TURN

* One `RTCPeerConnection` per online friend with a **negotiated** DataChannel
  (`id 0`, ordered, reliable). Lower uid always offers (no glare); the other
  side sends `p2p-hello`.
* ICE: public Google STUN + optional TURN from `--dart-define`. Setting
  *Relay allow karein* can disable TURN.
* Connection monitoring: `failed`/`closed` → tear down; `disconnected` → 6 s
  grace; 25 s connect timeout; exponential backoff (2 s → 2 min + jitter);
  reconnect on presence change, app resume and network change.
* Calls use a **separate** peer connection so file transfers never disturb media.
* Chunk size is negotiated from the remote SDP `a=max-message-size`
  (16–64 KB). Flow control is application-level: max 64 chunks in flight,
  receiver acks every 16 — this is the DataChannel backpressure.
* TURN infra: coturn on a small VPS (UDP 3478 + TCP/TLS 443 recommended), or a
  managed provider billed per GB. Only relayed sessions cost bandwidth; for
  5–7 friends a small VPS is usually enough. Verify current prices yourself.

## 6. SQLite schema (v2)

```
users(id PK, name, sign_pub, pending_sign_pub, verified, key_changed, updated_at)
chats(id PK, type dm|group, title, peer_id, created_at, last_message_at, unread)
chat_members(chat_id FK→chats, user_id, PK(chat_id,user_id))
messages(id PK uuid, chat_id FK, sender_id, kind, body, reply_to, created_at,
         received_at, is_outgoing, status, forwarded[v2])
media(message_id PK FK→messages, file_name, mime, size, sha256, local_path, complete, duration_ms)
delivery_status(message_id FK, recipient_id, state pending|sent|delivered|read|failed,
                attempts, last_attempt_at, updated_at, PK(message_id,recipient_id))
transfer_queue(message_id FK, peer_id, direction in|out, state queued|active|paused|done|failed,
               chunks_done, total_chunks, chunk_size, bytes_total, attempts, error, updated_at,
               PK(message_id,peer_id,direction))
read_receipts(message_id, reader_id, read_at, synced, PK(message_id,reader_id))
local_settings(key PK, value)
indexes[v2]: messages(chat_id,created_at), delivery_status(recipient_id,state),
             transfer_queue(peer_id,state), read_receipts(synced)
```

Migrations are an append-only list (`migrations` in `app_database.dart`),
run inside sqflite's upgrade transaction. Foreign keys are ON.

## 7. Delivery protocol (DataChannel)

Text frames are JSON envelopes `{"t": …}`; binary frames are file chunks
`[16-byte message uuid][uint32 BE index][payload]`.

```
A (sender)                                      B (receiver)
SQLite insert (pending)                         
── msg {id, chatId, body, ts} ─────────────►    authorise chat, INSERT-once
◄────────────────────────── ack {id} ──────     (always re-ack duplicates)
mark delivered

── file {id, size, sha256, chunkSize, total}►  INSERT-once, storage check,
◄──────────────────── file-req {id, from} ──   resume point = min(DB, .part size)
── chunk[from] … chunk[from+63] ──────────►    append to .part (serial writes)
◄──────────────── file-ack {id, upto} ─────    every 16 chunks (persisted)
…                                              SHA-256 of whole file
◄─────────── file-done {ok} + ack {id} ────    rename .part → final
mark delivered
◄───────────────── read {ids:[…]} ─────────    when chat opened (if enabled)
```

* Offline: message stays `pending` in A's SQLite. When both apps are open and
  online, PeerManager connects and `TransferEngine.flush()` sends everything.
* Duplicate prevention: UUID primary keys + insert-once + always-ack.
* Crash recovery on start: `sent → pending`, `active → paused`; orphan `.part`
  files cleaned; resumes from persisted chunk count.
* Integrity: mismatch → delete `.part`, restart (max 3), then `failed`.
* Retention: sender's copy of media is deleted N days after *all* recipients
  acknowledged (Settings; default 30, "Hamesha" = keep).

## 8. Background behaviour (honest matrix)

| Situation | What works |
|---|---|
| App open (foreground) | Everything: presence online, P2P links to online friends, instant delivery, typing, calls |
| App in background (recent) | Firebase listeners may live briefly; presence set **offline**; ongoing transfers continue only while Android keeps the process; no guarantee |
| App terminated | Nothing runs. If the optional Cloud Function is deployed, friends' apps can trigger a **content-free push**; tapping it opens the app, which then connects and receives |
| Device offline | Sending works locally (queued in SQLite). Delivery happens after both phones are online with the app open |

Why no foreground service / WorkManager: a long-running foreground service
for chat would need a permanent notification and Google Play's
foreground-service-type justification; WorkManager runs deferred work but
cannot keep a WebRTC session alive and the **sender** must also be online for
P2P delivery. RAABTA therefore delivers when both apps are open, and uses
FCM only to tell the friend to open the app. iOS is stricter still (not built here).

## 9. Security model

**What is encrypted, and how**
* Messages/files: DataChannel over DTLS 1.2+ (AES-GCM). Calls: DTLS-SRTP.
* DTLS alone only proves "encrypted to whoever answered the signaling". RAABTA
  makes it **end-to-end between the two devices** by signing every SDP/ICE
  signal with the sender's **Ed25519 device key** and verifying it against
  the key **pinned** for that friend (trust-on-first-use). The SDP contains the
  DTLS certificate fingerprint, so a server that swaps fingerprints breaks
  the signature. Users can compare 60-digit **safety numbers** in person.
* A changed key is never trusted automatically: signals are refused until the
  user accepts it on the safety-number screen.
* Only reviewed primitives (Ed25519 from `cryptography`, DTLS/SRTP from
  libwebrtc). No custom ciphers.

**Where keys live**: the Ed25519 private seed is generated on the phone and
stored in `flutter_secure_storage` (Android Keystore-backed). Public key in
`members/{uid}/signPub`. Pinned friend keys in SQLite `users`.

**What Firebase (Google) can still see**: who is a member (names, emails in
Auth), online/offline times, *that* two members exchanged signals and when
(including IP addresses inside ICE candidates), group names and membership,
FCM tokens. It cannot read messages, files or calls, and cannot inject a
connection without failing signature checks.

**Limitations (be aware)**
* No forward secrecy beyond DTLS sessions; no Signal-protocol double ratchet.
* Local data at rest is protected by Android's file-based encryption and the
  app sandbox; the SQLite file itself is not separately encrypted (SQLCipher
  could be added).
* A rooted/compromised phone exposes that phone's chats.
* Not independently audited.

Other protections: membership-gated rules, signal replay window (±2 min + nonce
cache), chat authorisation on every incoming message (dm id must match the
connected peer; group must contain both), size/name/hash validation,
path-safe file names, local-only media dirs.

## 10. Status (tested vs untested)

| Area | Implemented | Unit-tested | Device-tested |
|---|---|---|---|
| Auth + invite membership | ✅ | ❌ (needs emulator) | ❌ |
| SQLite schema, migrations, dedupe, delivery states | ✅ | ✅ written, **not run** | ❌ |
| Offline queue, acks, read receipts | ✅ | ✅ written, **not run** | ❌ |
| Chunked transfer, resume, SHA-256, corruption | ✅ | ✅ written, **not run** | ❌ |
| Signal signing, replay guard, safety numbers | ✅ | ✅ written, **not run** | ❌ |
| Presence, signaling, P2P links | ✅ | ❌ | ❌ |
| Audio/video calls | ✅ | ❌ | ❌ |
| Push wake-up (Cloud Function) | ✅ | ❌ | ❌ |
| Security rules | ✅ | ❌ (use emulator) | ❌ |
| UI screens (light/dark) | ✅ | ❌ | ❌ |

"Not run": the build machine had no Flutter SDK and no pub.dev access.
Run `flutter test` first and update this table.

## 11. Known issues / not done

* **Never compiled.** Expect a few fixes on first build (package versions,
  minor API differences).
* Group **calls** not implemented (1:1 only). Group messages fan out pairwise.
* Video messages open in the system player (no inline player).
* No message edit/delete-for-everyone, no search inside chats, no backup/export.
* Typing indicator only when a direct link exists.
* Web build not supported (sqflite/WebRTC file transfer are mobile-first).
  iOS: code is mostly portable but Info.plist permissions, APNs and testing are not done.
* "Missed call" while the app is terminated depends on the optional push.
* Storage-space check uses Android `StatFs` via `MainActivity.kt` (added by
  `tool/setup_android.dart`); without it the check is skipped.

## 12. Roadmap → phases

| Phase | Content | Code location | State |
|---|---|---|---|
| 1 | Setup, branding, auth, UI | `core/`, `features/`, `auth_service.dart` | written |
| 2 | SQLite + local storage | `data/` | written + tests |
| 3 | Presence + signaling | `services/firebase/` | written |
| 4 | Real-time text | `transfer_engine.dart`, `outbox.dart` | written + tests |
| 5 | Offline queue + acks | same + repositories | written + tests |
| 6 | WebRTC P2P | `services/rtc/peer_manager.dart` | written |
| 7 | Media transfer | `transfer_engine.dart`, `media_store.dart` | written + tests |
| 8 | Calls | `services/rtc/call_service.dart`, `features/call/` | written |
| 9 | Security + background | `services/security/`, rules, §8–9 | written + tests |
| 10 | Testing, perf, release | `test/`, README checklist | **your turn on devices** |

Release prep (after tests pass): app icon (`flutter_launcher_icons`), signing
key (`android/key.properties`, never committed), `flutter build apk --release`
or `appbundle`, shrinker rules if R8 strips WebRTC classes.
