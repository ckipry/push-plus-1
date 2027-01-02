// Edge Function "push" (verify_jwt aus). Verschickt die Nachrichten aus lp_outbox per Web Push.
// Zugang: nur die Datenbank kennt den Wert von x-lp-hook.
import webpush from "npm:web-push@3.6.7";
import { createClient } from "npm:@supabase/supabase-js@2.45.4";

const subject = Deno.env.get("SUPABASE_URL")!;
const db = createClient(subject, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });

async function config(): Promise<Record<string, string>> {
  const { data, error } = await db.from("lp_config").select("key,value");
  if (error) throw error;
  return Object.fromEntries(data.map((r: { key: string; value: string }) => [r.key, r.value]));
}

Deno.serve(async (req: Request) => {
  try {
    let cfg = await config();
    const hook = req.headers.get("x-lp-hook");
    if (!cfg.hook || hook !== cfg.hook) return new Response("Nicht erlaubt", { status: 403 });
    if (!cfg.vapid_pub) {                       // Schlüssel einmalig erzeugen
      const k = webpush.generateVAPIDKeys();
      const { error } = await db.rpc("lp_vapid_init", { pub: k.publicKey, priv: k.privateKey });
      if (error) throw error;
      cfg = await config();
    }
    // Abholen und löschen in einem Schritt, damit nichts doppelt rausgeht
    const out = await db.from("lp_outbox").delete().gt("id", 0).select("player_id,title,body,tag");
    if (out.error) throw out.error;
    if (!out.data.length) return Response.json({ sent: [] });
    const dev = await db.from("lp_push").select("player_id,endpoint,p256dh,auth").in("player_id", [...new Set(out.data.map((o) => o.player_id))]);
    if (dev.error) throw dev.error;
    const jobs = out.data.flatMap((o) => dev.data.filter((d) => d.player_id === o.player_id).map((d) => ({ o, d })));
    const sent = await Promise.all(jobs.map(async ({ o, d }) => {
      try {
        const r = await webpush.sendNotification(
          { endpoint: d.endpoint, keys: { p256dh: d.p256dh, auth: d.auth } },
          JSON.stringify({ title: o.title, body: o.body, tag: o.tag }),
          { vapidDetails: { subject, publicKey: cfg.vapid_pub, privateKey: cfg.vapid_priv }, TTL: 3600, urgency: "high", timeout: 10000 });
        return String(r.statusCode);
      } catch (e) {
        const code = (e as { statusCode?: number }).statusCode ?? 0;
        if (code === 404 || code === 410) await db.rpc("lp_gone", { ep: d.endpoint });
        const why = String((e as { body?: string }).body || (e as Error).message).slice(0, 200);
        console.error("push", code, why);
        return `${code} ${why}`;
      }
    }));
    return Response.json({ sent });
  } catch (e) {
    console.error("Fehler", (e as Error).message ?? e);
    return new Response("Fehler", { status: 500 });
  }
});
