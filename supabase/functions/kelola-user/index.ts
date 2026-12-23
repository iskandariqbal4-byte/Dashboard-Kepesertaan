// Edge Function "kelola-user": membuat akun, mereset password, dan menghapus akun.
// Izin diperiksa database (is_admin) memakai sesi pemanggil. Kunci rahasia hanya ada di server
// dan disediakan otomatis oleh Supabase; tidak perlu ditulis di mana pun.
import { createClient } from "npm:@supabase/supabase-js@2.121.0";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const reply = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });

function key(jsonName: string, legacyName: string): string {
  const raw = Deno.env.get(jsonName);
  if (raw) {
    try {
      const keys = JSON.parse(raw);
      const k = keys.default ?? Object.values(keys)[0];
      if (k) return k as string;
    } catch { /* pakai kunci lama */ }
  }
  return Deno.env.get(legacyName) ?? "";
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return reply(405, { error: "Metode tidak didukung" });

  const authorization = req.headers.get("Authorization") ?? "";
  if (!authorization) return reply(401, { error: "Belum masuk" });

  const url = Deno.env.get("SUPABASE_URL")!;
  const opts = { auth: { persistSession: false, autoRefreshToken: false } };
  const caller = createClient(url, key("SUPABASE_PUBLISHABLE_KEYS", "SUPABASE_ANON_KEY"), {
    ...opts,
    global: { headers: { Authorization: authorization } },
  });
  const { data: allowed, error: denied } = await caller.rpc("is_admin");
  if (denied || allowed !== true) return reply(403, { error: "Hanya admin yang bisa mengelola user" });

  let b: Record<string, unknown>;
  try {
    b = await req.json();
  } catch {
    return reply(400, { error: "Permintaan tidak valid" });
  }
  const text = (k: string) => (typeof b[k] === "string" ? (b[k] as string).trim() : "");
  const password = typeof b.password === "string" ? b.password : "";
  const admin = createClient(url, key("SUPABASE_SECRET_KEYS", "SUPABASE_SERVICE_ROLE_KEY"), opts).auth.admin;

  if (b.action === "create") {
    if (!/^\S+@\S+\.\S+$/.test(text("email"))) return reply(400, { error: "Email tidak valid" });
    if (password.length < 8) return reply(400, { error: "Password minimal 8 karakter" });
    const { data, error } = await admin.createUser({ email: text("email"), password, email_confirm: true });
    if (error) {
      return reply(400, { error: error.code === "email_exists" ? "Email ini sudah punya akun" : error.message });
    }
    const saved = await caller.rpc("save_member", { uid: data.user.id, new_name: text("name"), new_role: text("role") });
    if (saved.error) {
      await admin.deleteUser(data.user.id);
      return reply(400, { error: saved.error.message });
    }
    return reply(200, { user_id: data.user.id });
  }

  const uid = text("user_id");
  if (!/^[0-9a-f-]{36}$/i.test(uid)) return reply(400, { error: "User tidak valid" });

  if (b.action === "reset_password") {
    if (password.length < 8) return reply(400, { error: "Password minimal 8 karakter" });
    const { error } = await admin.updateUserById(uid, { password });
    if (error) return reply(400, { error: error.message });
    await caller.rpc("log_password_reset", { uid });
    return reply(200, { ok: true });
  }

  if (b.action === "delete") {
    // Akses dicabut lebih dulu; fungsi database ini juga menolak admin menghapus dirinya sendiri.
    const removed = await caller.rpc("remove_member", { uid });
    if (removed.error) return reply(400, { error: removed.error.message });
    const { error } = await admin.deleteUser(uid);
    if (error) return reply(400, { error: "Akses sudah dicabut, tetapi akun gagal dihapus: " + error.message });
    return reply(200, { ok: true });
  }

  return reply(400, { error: "Aksi tidak dikenal" });
});
