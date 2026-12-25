import { createClient } from "npm:@supabase/supabase-js@2";
import webpush from "npm:web-push@3.6.7";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...corsHeaders, "Content-Type": "application/json" } });

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);
  try {
    const authorization = req.headers.get("Authorization") || "";
    if (!authorization.startsWith("Bearer ")) return json({ error: "Unauthorized" }, 401);
    const url = Deno.env.get("SUPABASE_URL")!;
    const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
    const publicKey = Deno.env.get("VAPID_PUBLIC_KEY")!;
    const privateKey = Deno.env.get("VAPID_PRIVATE_KEY")!;
    const subject = Deno.env.get("VAPID_SUBJECT") || "mailto:admin@simorgh.local";
    if (!url || !serviceKey || !publicKey || !privateKey) {
      return json({ error: "Push service secrets are not configured" }, 503);
    }
    const accessToken = authorization.slice("Bearer ".length).trim();
    if (!accessToken) return json({ error: "Unauthorized" }, 401);
    const admin = createClient(url, serviceKey, { auth: { persistSession: false } });
    const { data: userData, error: authError } = await admin.auth.getUser(accessToken);
    if (authError || !userData.user) {
      console.error("Push auth verification failed", authError?.message || "No user returned");
      return json({ error: "User session could not be verified" }, 401);
    }
    const { data: role, error: roleError } = await admin.from("user_roles").select("user_id,role").eq("user_id", userData.user.id).eq("role", "super_admin").maybeSingle();
    if (roleError) {
      console.error("Push role lookup failed", { code: roleError.code, message: roleError.message, details: roleError.details, hint: roleError.hint });
      return json({ error: "Could not verify super_admin role", code: roleError.code || null }, 500);
    }
    if (!role) {
      console.warn("Push forbidden: authenticated user has no super_admin role", { user_id: userData.user.id });
      return json({ error: "Forbidden: super_admin role not found for authenticated user" }, 403);
    }

    const body = await req.json();
    const userIds = Array.isArray(body.user_ids) ? [...new Set(body.user_ids.filter((x: unknown) => typeof x === "string"))] : [];
    const title = String(body.title || "").trim().slice(0, 120);
    const message = String(body.body || "").trim().slice(0, 4000);
    const link = body.link_url ? String(body.link_url).trim() : "/";
    if (!userIds.length || userIds.length > 500 || !title || !message) return json({ error: "Invalid notification payload" }, 400);
    if (link !== "/" && !/^https?:\/\//i.test(link)) return json({ error: "Invalid notification URL" }, 400);

    webpush.setVapidDetails(subject, publicKey, privateKey);
    const { data: subscriptions, error: queryError } = await admin.from("push_subscriptions").select("endpoint,user_id,subscription").in("user_id", userIds);
    if (queryError) throw queryError;
    let sent = 0, failed = 0;
    const stale: string[] = [];
    await Promise.all((subscriptions || []).map(async (row) => {
      try {
        await webpush.sendNotification(row.subscription, JSON.stringify({ title, body: message, url: link, tag: "simorgh-admin" }));
        sent++;
      } catch (error) {
        failed++;
        const status = (error as { statusCode?: number }).statusCode;
        if (status === 404 || status === 410) stale.push(row.endpoint);
      }
    }));
    if (stale.length) await admin.from("push_subscriptions").delete().in("endpoint", stale);
    return json({ sent, failed, no_subscriptions: Math.max(0, userIds.length - new Set((subscriptions || []).map((x) => x.user_id)).size) });
  } catch (error) {
    console.error("send-admin-push failed", error);
    return json({ error: error instanceof Error ? error.message : "Push delivery failed" }, 500);
  }
});
