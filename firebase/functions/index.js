/**
 * RAABTA — optional push "wake-up" function.
 *
 * When a friend is offline, the sender's app writes /wake/{uid}/{id}
 * ({from, kind, ts}). This function turns it into an FCM notification so the
 * friend opens the app; the phones then connect directly (WebRTC) and the
 * queued messages/files flow peer-to-peer.
 *
 * The push contains NO message content, only "X ne message bheja hai".
 * Requires the Firebase Blaze (pay-as-you-go) plan. For 5–7 friends the
 * usage stays far inside the free quota, but a billing account is needed.
 */
const { onValueCreated } = require("firebase-functions/v2/database");
const { initializeApp } = require("firebase-admin/app");
const { getDatabase } = require("firebase-admin/database");
const { getMessaging } = require("firebase-admin/messaging");

initializeApp();

const MIN_GAP_MS = 30 * 1000; // at most one push per sender->recipient per 30 s

exports.wakeRecipient = onValueCreated("/wake/{uid}/{id}", async (event) => {
  const { uid } = event.params;
  const data = event.data.val() || {};
  const db = getDatabase();
  await event.data.ref.remove();

  if (typeof data.from !== "string") return;
  const kind = data.kind === "call" ? "call" : "message";

  // Simple rate limit (server-side only path).
  const gateRef = db.ref(`_pushGate/${uid}/${data.from}_${kind}`);
  const gate = await gateRef.transaction((last) => {
    const now = Date.now();
    if (last && now - last < MIN_GAP_MS && kind === "message") return; // abort
    return now;
  });
  if (!gate.committed) return;

  const [tokenSnap, nameSnap] = await Promise.all([
    db.ref(`tokens/${uid}`).get(),
    db.ref(`members/${data.from}/name`).get(),
  ]);
  const token = tokenSnap.val();
  if (!token) return;
  const name = nameSnap.val() || "A friend";

  const notification =
    kind === "call"
      ? { title: `${name} is calling you`, body: "Open RAABTA to answer" }
      : { title: "RAABTA", body: `${name} sent you a message — open the app to receive it` };

  try {
    await getMessaging().send({
      token,
      notification,
      data: { kind, from: data.from },
      android: { priority: "high", ttl: kind === "call" ? 45000 : 86400000 },
    });
  } catch (err) {
    if (err && err.code === "messaging/registration-token-not-registered") {
      await db.ref(`tokens/${uid}`).remove();
    } else {
      console.error("push failed", err && err.code);
    }
  }
});
