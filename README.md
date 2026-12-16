# RAABTA (رابطہ) — Har Dil Ka Rabta.

5–7 doston ke liye private messenger. Messages, photos, videos, voice notes aur
documents **seedha phone se phone** (WebRTC) jate hain aur **sirf phones par**
(SQLite + local files) save hote hain. Firebase sirf login, online status,
connection signaling aur (optional) push "wake-up" ke liye hai. **Firebase
Storage ya koi cloud media storage use nahi hota.**

> ⚠️ **Status — imaandari se:** ye code ek aisi machine par likha gaya jahan
> Flutter SDK aur pub.dev blocked the. Is liye **na compile hua, na tests chale,
> na kisi phone par test hua.** Pehli `flutter run` par chhoti compile errors
> aa sakti hain (package versions / API signatures). Har feature ko "planned +
> implemented, untested" samjhein jab tak aap neeche wali test checklist poori
> na kar lein. Details: [docs/ARCHITECTURE.md › Status](docs/ARCHITECTURE.md#10-status-tested-vs-untested).

---

## 1. Zaroori cheezein

| Cheez | Version |
|---|---|
| Flutter | 3.24+ (Dart 3.5+) — `flutter --version` |
| Android Studio | Flutter + Dart plugins ke saath |
| JDK | 17 (Android Studio ke saath aata hai) |
| Node.js | 20 — sirf agar push Cloud Function deploy karni ho |
| Firebase CLI | `npm i -g firebase-tools` |
| FlutterFire CLI | `dart pub global activate flutterfire_cli` |
| 2 Android phones | Calls/P2P test karne ke liye (emulator par camera/P2P limited) |

## 2. Project banayein (Android folder generate karna)

Ye zip sirf `lib/`, `test/`, `firebase/`, `tool/` deta hai. Android ka boilerplate
Flutter khud banata hai:

```bash
cd raabta_app
flutter create --org com.raabta --project-name raabta --platforms android .
flutter pub get
dart run tool/setup_android.dart
```

> Update ke baad `dart run tool/setup_android.dart` **dobara** chalayein — yeh contacts
> permission aur contacts channel add karta hai.

`flutter create .` existing files (jaise `lib/main.dart`, `pubspec.yaml`) ko
**overwrite nahi** karta. `setup_android.dart` minSdk 24 set karta hai,
permissions (camera, mic, notifications…) manifest mein dalta hai aur
`MainActivity.kt` mein free-storage check ka chhota channel add karta hai.

## 3. Firebase setup

1. <https://console.firebase.google.com> par naya project banayein (Analytics zaroori nahi).
2. **Authentication › Sign-in method › Email/Password** enable karein.
3. **Realtime Database › Create database** (aapke qareeb ka region, *locked mode*).
4. Project root mein:
   ```bash
   firebase login
   flutterfire configure --platforms=android
   ```
   Ye `lib/firebase_options.dart` (asli config) aur `android/app/google-services.json`
   bana deta hai aur Gradle plugin jod deta hai. (Ye public client config hai —
   secret nahi. Admin keys kabhi app mein nahi dalti.)
5. Security rules deploy karein:
   ```bash
   cd firebase
   firebase use --add          # apna project chunein
   firebase deploy --only database
   ```
6. **Invite codes banayein** (pehle user samet har dost ke liye ek):
   Realtime Database › Data mein `invites` ke neeche child banayein:
   ```
   invites
     YAAR-7K2Q   { "createdBy": "admin" }
     YAAR-M4P9   { "createdBy": "admin" }
   ```
   Code: 6–24 characters, sirf `A-Z 0-9 -`. Har code ek dafa chalta hai.

### Push notifications (optional, Blaze plan)

Jab dost ki app band ho, app usay ek **khaali** notification ("Sana ne message
bheja hai — app kholein") bhijwa sakti hai. Iske liye Cloud Function chahiye,
jo sirf **Blaze (pay-as-you-go)** plan par deploy hoti hai (billing account /
card lagana padta hai; 5–7 logon ka use free quota ke andar rehna chahiye,
lekin Firebase ki current pricing khud check karein).

```bash
cd firebase/functions && npm install && cd ..
firebase deploy --only functions
```

Function ke baghair bhi app chalti hai — bas band app ko notification nahi
milegi; dost app kholega to queue wale messages aa jayenge (agar aap bhi us
waqt online hon).

## 4. TURN server (zaroori nahi, lekin recommended)

Kai mobile networks (khaas kar 4G CGNAT) direct P2P nahi hone dete. Aise mein
TURN relay chahiye. Relay sirf encrypted packets aage karta hai, parh nahi sakta.

* **Khud host:** [coturn](https://github.com/coturn/coturn) ek chhote VPS par
  (aam taur par chand dollar mahana; bandwidth wahi kharch hogi jo relayed
  calls/files lein).
* **Managed TURN:** per-GB charge karte hain — provider ki current pricing dekhein.

Credentials build time par dein (code mein hardcode nahi):

```bash
cp dart_defines.example.json dart_defines.json   # git-ignored
# values bharein, phir:
flutter run --dart-define-from-file=dart_defines.json
```

Android Studio: *Run › Edit Configurations › Additional run args* mein
`--dart-define-from-file=dart_defines.json` likh dein.

## 5. Chalayein

```bash
flutter run              # phone USB se connected, USB debugging on
flutter test             # unit + integration tests (SQLite via ffi)
```

Linux par `flutter test` ke liye `sudo apt install libsqlite3-dev` chahiye ho
sakta hai. Windows/macOS par sqlite bundled hai.

## 6. Pehli dafa kaise use karein

Login **phone number + password** se hota hai (OTP/SMS nahi — Firebase SMS sirf
paid Blaze plan par bhejta hai). Number SMS se verify nahi hota; group invite-only
hai is liye yeh 5–7 doston ke liye theek hai.

1. Sab se pehla banda: *Naya account banayein* → naam, number, password, **invite code khaali** → woh **admin** ban jata hai.
2. Admin: *Settings › Dost invite karein* → code banaye → dost ko bheje.
3. Dost: *Naya account banayein* → apna number + admin ka code.
4. App phone ke **contacts** parhti hai (permission mangti hai) aur dikhati hai kaun RAABTA par hai — aap ke saved naam ke saath. Contacts phone se bahar nahi jate.
5. Chats tab mein **(+)** → contact chunein ya naam/number se search karein → chat.
6. *Settings › Profile* → photo, naam, About. Photo doston ko **P2P** jati hai (server par sirf uska hash).

## 7. Test checklist (2 asli phones par)

- [ ] Register + login, ghalat/used invite code reject
- [ ] Text: dono online → foran single → double tick → read (blue)
- [ ] B ki app band → A message bhejta hai (clock) → B app kholta hai (A ki app bhi khuli) → deliver
- [ ] 200 MB video: beech mein Wi-Fi band/on → transfer wahi se resume
- [ ] Photo, voice note, PDF, audio file — khulti/chalti hain
- [ ] Group: 3 phones, "x/y ko deliver" sahi
- [ ] Audio + video call, mute/camera/speaker, 4G par (TURN ke saath aur baghair)
- [ ] Camera/mic permission deny → saaf error
- [ ] App force-stop during transfer → dobara kholne par resume
- [ ] Reply, forward, delete-for-me, dark mode
- [ ] Rules: [Firebase Emulator](https://firebase.google.com/docs/emulator-suite) mein non-member ka `members`/`signals` read fail ho

Har item ka nateeja `docs/ARCHITECTURE.md` ke Status table mein update karein.

## 8. Mazeed

* Architecture, schema, security model, background behaviour, roadmap:
  [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)
* Known issues: wahin, section 11.

## Notifications, tones and receiving while closed (v6)

* **Settings › Notifications & sounds**: message tone and call ringtone (phone default, any phone tone, your own audio file, or silent), message preview on/off, in-app sounds, test notification.
* **Receive when app is closed** (on by default): a small foreground service ("Raabta is connected") keeps the Firebase listeners and P2P links alive after you close or swipe away the app. It restarts after a reboot. Friends see you as *reachable*, so their phones connect to you and messages/calls arrive.
* **Incoming calls** ring with the chosen ringtone; when the app is closed they show as a full-screen call notification with Answer / Decline.
* **Fast resume**: one Flutter engine is kept for the whole process. Reopening the app goes back to where you were instead of restarting; membership is cached so a cold start does not wait for the network.

Limits (honest):
* If the phone itself kills the app (OPPO/Realme/Xiaomi battery managers, force-stop), nothing can arrive until it is opened again. Messages wait in the sender's outbox and are delivered then. Allow *Auto launch*, *Background activity* and *Battery: unrestricted* for Raabta.
* Without the optional Blaze Cloud Function there is no push to wake a killed app.
* Custom audio files need Android 10+. Android 14+ may require allowing *full-screen notifications* (button in the screen above).

After updating: `dart run tool/setup_android.dart` again (writes MainActivity.kt + RaabtaNative.kt and the manifest entries), then `flutter clean` and `flutter run`. Publish the updated `firebase/database.rules.json` (adds `status/$uid/reachable`).

## v8 — WhatsApp-style chat features

* **Ticks**: ✓ grey = sent from your phone (waiting for friend), ✓✓ grey = delivered, ✓✓ blue = read. Times are shown as 12-hour AM/PM.
* **Reply**: swipe a message to the right, or long-press › Reply. Tap a quote to jump to the original.
* **Long-press = select mode**: reply, react (emoji), star, copy, forward (to chats or contacts), delete for me / for everyone.
* **Chat ⋮ menu**: Contact/Group info, Search (highlights + ↑↓), Select messages, Mute (8 h / 1 week / always), Notification tone per chat, Disappearing messages (24 h / 7 d / 90 d, synced to everyone, starred kept), Chat theme (colours or your photo), Favourites, Lists (filter chips on the chat list), Export chat (.txt to Downloads/Raabta), Close chat, Send call link, Schedule call (reminder on every phone), Report to admin, Block/Unblock, Clear chat, Delete chat.
* **Tones**: Settings › Notifications & sounds lists every tone saved on the phone (notification tones, ringtones, alarms) or your own audio file, separately for: message received, group message, message sent, incoming call, outgoing call (ringback). Each chat can also have its own tone.
* **Photos**: profile and group photos with a crop/zoom/rotate screen. Photos are saved on each phone only; Firebase stores just a hash. Photos now travel in small pieces, which fixes photos never arriving (a WebRTC message can't be bigger than ~64 KB).
* **Privacy**: no automatic chats for every member. Friends/New chat/New group only show members saved in your phone's contacts (or people you already chat with); others appear only if you type their full number.
* **Admin**: Settings › Reports. Invite codes can be shared straight to WhatsApp/SMS.

After updating: add `image: ^4.2.0` to pubspec (included), run `dart run tool/setup_android.dart` again, `flutter clean`, `flutter pub get`, and publish the updated `firebase/database.rules.json` (adds `groups/$gid/photoHash` and `/reports`).

Limits: group calls are not available (call links/scheduled calls in groups call the host 1:1). Blocking is enforced on your phone; a blocked person can still see your online status. Scheduled-call reminders may be a few minutes late on phones that don't allow exact alarms.

## v9 — own tones, stronger background connection

* Raabta ships its own 9 tones (`android/app/src/main/res/raw/raabta_*.mp3`) and uses them by default:
  message notification, group message, message in the open chat, message sent, incoming voice call,
  incoming video call, outgoing ringback, scheduled-call reminder (+ one extra "Chime").
  Every one can be changed in Settings › Notifications & sounds (Raabta tones, phone tones, your own file, phone default, silent).
* Background: Wi-Fi lock while the connection runs, restart after the app is swiped away, a watchdog alarm every
  15 minutes that restarts the connection if the phone stopped it, exact alarms (USE_EXACT_ALARM), and a one-time
  "3 steps" sheet (notifications, battery "Don't optimize", maker's Auto-launch page — OPPO/Realme/Xiaomi/Vivo/Huawei/Samsung).
* Honest limit: after **Force stop** Android blocks every alarm/receiver of the app until it is opened again; and if the phone
  is not allowed to keep Raabta running (battery saver / auto-launch off), nothing can arrive until the app opens.
