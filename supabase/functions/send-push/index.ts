import {
  ApplicationServer,
  importVapidKeys,
  PushMessageError,
} from "jsr:@negrel/webpush@0.5.0";
import { createClient } from "npm:@supabase/supabase-js@2";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL") ?? "";
const SERVICE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
const VAPID_PUBLIC_KEY = Deno.env.get("VAPID_PUBLIC_KEY") ?? "";
const VAPID_PRIVATE_KEY = Deno.env.get("VAPID_PRIVATE_KEY") ?? "";
const VAPID_SUBJECT = Deno.env.get("VAPID_SUBJECT") ?? "";
const WEBHOOK_SECRET = Deno.env.get("PUSH_WEBHOOK_SECRET") ?? "";

function decodeBase64Url(value: string): Uint8Array {
  const normalized = value.replace(/-/g, "+").replace(/_/g, "/");
  const binary = atob(normalized + "=".repeat((4 - normalized.length % 4) % 4));
  return Uint8Array.from(binary, (c) => c.charCodeAt(0));
}
function encodeBase64Url(value: Uint8Array): string {
  let binary = "";
  for (const byte of value) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/g, "");
}
function makeVapidJwk() {
  const publicBytes = decodeBase64Url(VAPID_PUBLIC_KEY);
  const privateBytes = decodeBase64Url(VAPID_PRIVATE_KEY);
  if (publicBytes.length !== 65 || privateBytes.length !== 32) {
    throw new Error("Invalid VAPID key format");
  }
  const publicJwk = {
    kty: "EC",
    crv: "P-256",
    x: encodeBase64Url(publicBytes.slice(1, 33)),
    y: encodeBase64Url(publicBytes.slice(33, 65)),
    ext: true,
  };
  return {
    publicKey: publicJwk,
    privateKey: { ...publicJwk, d: encodeBase64Url(privateBytes), key_ops: ["sign"] },
  };
}
function validEndpoint(subscription: any): boolean {
  try {
    const endpoint = new URL(subscription?.endpoint ?? "");
    const host = endpoint.hostname.toLowerCase();
    const allowedHost = host === "fcm.googleapis.com" || host.endsWith(".fcm.googleapis.com") ||
      host === "updates.push.services.mozilla.com" || host.endsWith(".push.services.mozilla.com") ||
      host === "web.push.apple.com" || host.endsWith(".push.apple.com") || host.endsWith(".notify.windows.com");
    return endpoint.protocol === "https:" && !endpoint.username && !endpoint.password && !endpoint.port &&
      allowedHost && typeof subscription?.keys?.p256dh === "string" &&
      typeof subscription?.keys?.auth === "string";
  } catch {
    return false;
  }
}

const json = (status: number, body: Record<string, unknown>) =>
  Response.json(body, { status, headers: { "Cache-Control": "no-store" } });

Deno.serve(async (req) => {
  if (req.method !== "POST") return json(405, { error: "method_not_allowed" });
  if (!WEBHOOK_SECRET || req.headers.get("x-webhook-secret") !== WEBHOOK_SECRET) {
    return json(401, { error: "unauthorized" });
  }
  if (!SUPABASE_URL || !SERVICE_KEY || !VAPID_PUBLIC_KEY || !VAPID_PRIVATE_KEY || !VAPID_SUBJECT) {
    console.error("Push configuration is incomplete");
    return json(503, { error: "push_not_configured" });
  }

  let payload: any;
  try {
    const raw = await req.text();
    if (raw.length > 64_000) return json(413, { error: "payload_too_large" });
    payload = JSON.parse(raw);
  } catch {
    return json(400, { error: "invalid_json" });
  }
  if (payload?.type !== "INSERT" || payload?.schema !== "public" || payload?.table !== "notifications") {
    return json(200, { ignored: true });
  }
  const notification = payload.record;
  if (!notification?.user_id) return json(400, { error: "missing_user_id" });

  const supabase = createClient(SUPABASE_URL, SERVICE_KEY, {
    auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
  });

  const { data: subscriptions, error } = await supabase
    .from("ab_push_subscriptions")
    .select("id,user_id,endpoint,subscription")
    .eq("user_id", notification.user_id)
    .limit(20);
  if (error) {
    console.error("Subscription lookup failed", error.message);
    return json(500, { error: "subscription_lookup_failed" });
  }
  if (!subscriptions?.length) return json(200, { success: true, sent: 0, failed: 0 });

  let appServer: any;
  try {
    const vapidKeys = await importVapidKeys(makeVapidJwk());
    appServer = await ApplicationServer.new({ contactInformation: VAPID_SUBJECT, vapidKeys });
  } catch (error) {
    console.error("VAPID initialization failed", String(error));
    return json(503, { error: "invalid_vapid_configuration" });
  }

  const kind = String(notification.kind ?? "notification");
  const title = typeof notification.title === "string" ? notification.title.slice(0, 100) : "AppleBook";
  // Keep message previews and private content out of push payloads.
  const body = kind === "message" || kind === "message_reply"
    ? (kind === "message_reply" ? "Вам ответили на сообщение." : "У вас новое сообщение.")
    : (typeof notification.body === "string" ? notification.body.slice(0, 180) : "У вас новое уведомление.");
  const pushBody = JSON.stringify({ title, body, url: "/" });

  let sent = 0;
  let failed = 0;
  let removed = 0;
  await Promise.all(subscriptions.map(async (row) => {
    const subscription = row.subscription;
    if (!row.id || row.user_id !== notification.user_id || !validEndpoint(subscription)) {
      if (row.id) {
        const { error: deleteError } = await supabase.from("ab_push_subscriptions")
          .delete().eq("id", row.id).eq("user_id", notification.user_id);
        if (!deleteError) removed++;
      }
      failed++;
      return;
    }
    try {
      const subscriber = appServer.subscribe({
        endpoint: subscription.endpoint,
        keys: { p256dh: subscription.keys.p256dh, auth: subscription.keys.auth },
      });
      await subscriber.pushTextMessage(pushBody, { ttl: 3600 });
      sent++;
    } catch (error) {
      failed++;
      if (error instanceof PushMessageError && [404, 410].includes(error.response.status)) {
        const { error: deleteError } = await supabase.from("ab_push_subscriptions")
          .delete().eq("id", row.id).eq("user_id", notification.user_id);
        if (!deleteError) removed++;
      } else {
        console.error("Push delivery failed", String(error));
      }
    }
  }));

  return json(200, { success: true, sent, failed, removed });
});
