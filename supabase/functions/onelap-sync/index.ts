import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";

const corsHeaders: Record<string, string> = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
};

const ONELAP_BASE = "https://api-fitness.rfsvr.com";
const ONELAP_API_KEY = "6b14dcd729a8234487734f50c6335995";
const ONELAP_APP_VERSION = "1.9.1";
const ONELAP_PLATFORM_IOS = "43";
const ONELAP_USER_AGENT = "wanlu/1.9.1 (iPhone; iOS 26.5.2; Scale/3.00)";

const MAX_FIT_BYTES = 10 * 1024 * 1024;
const MAX_SYNCED_KEYS = 500;
const CACHE_TTL_MS = 10 * 60 * 1000;

interface CachedUserAddrs {
  expiresAt: number;
  addrs: Map<string, string>;
}

const addrCache = new Map<string, CachedUserAddrs>();

interface OnelapConnectionRow {
  user_id: string;
  account_label: string;
  onelap_uid: string;
  onelap_region: string;
  encrypted_token: string;
  synced_file_keys: string[] | null;
  auto_sync_enabled: boolean;
  last_sync_at: string | null;
  last_sync_status: string | null;
  last_sync_error: string | null;
  last_imported_count: number;
}

interface PendingActivity {
  file_key: string;
  file_name: string;
  started_at_sec: number;
  file_addr: string;
}

class OnelapTokenExpiredError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "OnelapTokenExpiredError";
  }
}

function json(data: unknown, status = 200): Response {
  return new Response(JSON.stringify(data), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

function bytesToBase64(bytes: Uint8Array): string {
  let binary = "";
  for (let i = 0; i < bytes.length; i++) {
    binary += String.fromCharCode(bytes[i]);
  }
  return btoa(binary);
}

function base64ToBytes(b64: string): Uint8Array {
  const binary = atob(b64);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) {
    bytes[i] = binary.charCodeAt(i);
  }
  return bytes;
}

// Pure TypeScript RFC 1321 MD5 (UTF-8 input -> lowercase hex)
const MD5_S = [
  7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
  5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
  4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
  6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21,
];

const MD5_K = Array.from({ length: 64 }, (_, i) =>
  Math.floor(Math.abs(Math.sin(i + 1)) * 0x100000000) >>> 0
);

function md5Hex(input: string): string {
  const src = new TextEncoder().encode(input);
  const bitLen = src.length * 8;
  const padLen = ((56 - ((src.length + 1) % 64)) + 64) % 64;
  const buf = new Uint8Array(src.length + 1 + padLen + 8);
  buf.set(src);
  buf[src.length] = 0x80;

  const view = new DataView(buf.buffer);
  view.setUint32(buf.length - 8, bitLen >>> 0, true);
  view.setUint32(buf.length - 4, Math.floor(bitLen / 0x100000000) >>> 0, true);

  let a0 = 0x67452301;
  let b0 = 0xefcdab89;
  let c0 = 0x98badcfe;
  let d0 = 0x10325476;

  for (let offset = 0; offset < buf.length; offset += 64) {
    const M = new Uint32Array(16);
    for (let j = 0; j < 16; j++) {
      M[j] = view.getUint32(offset + j * 4, true);
    }
    let A = a0;
    let B = b0;
    let C = c0;
    let D = d0;

    for (let i = 0; i < 64; i++) {
      let F = 0;
      let g = 0;
      if (i < 16) {
        F = (B & C) | (~B & D);
        g = i;
      } else if (i < 32) {
        F = (D & B) | (~D & C);
        g = (5 * i + 1) % 16;
      } else if (i < 48) {
        F = B ^ C ^ D;
        g = (3 * i + 5) % 16;
      } else {
        F = C ^ (B | ~D);
        g = (7 * i) % 16;
      }
      F = (F + A + MD5_K[i] + M[g]) >>> 0;
      A = D;
      D = C;
      C = B;
      const rot = MD5_S[i];
      B = (B + (((F << rot) | (F >>> (32 - rot))) >>> 0)) >>> 0;
    }

    a0 = (a0 + A) >>> 0;
    b0 = (b0 + B) >>> 0;
    c0 = (c0 + C) >>> 0;
    d0 = (d0 + D) >>> 0;
  }

  const out = new Uint8Array(16);
  const outView = new DataView(out.buffer);
  outView.setUint32(0, a0, true);
  outView.setUint32(4, b0, true);
  outView.setUint32(8, c0, true);
  outView.setUint32(12, d0, true);
  return Array.from(out)
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
}

async function deriveAesKey(secretBase: string): Promise<CryptoKey> {
  const material = new TextEncoder().encode(`velasso-onelap-v1:${secretBase}`);
  const digest = await crypto.subtle.digest("SHA-256", material);
  return crypto.subtle.importKey(
    "raw",
    digest,
    { name: "AES-GCM" },
    false,
    ["encrypt", "decrypt"],
  );
}

async function encryptToken(token: string, secretBase: string): Promise<string> {
  const key = await deriveAesKey(secretBase);
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const pt = new TextEncoder().encode(token);
  const ctBuf = await crypto.subtle.encrypt({ name: "AES-GCM", iv }, key, pt);
  return `v1:${bytesToBase64(iv)}:${bytesToBase64(new Uint8Array(ctBuf))}`;
}

async function decryptToken(
  encoded: string,
  secretBase: string,
): Promise<string> {
  const parts = encoded.split(":");
  if (parts.length !== 3 || parts[0] !== "v1") {
    throw new Error("Invalid encrypted token format");
  }
  const key = await deriveAesKey(secretBase);
  const iv = base64ToBytes(parts[1]);
  const ct = base64ToBytes(parts[2]);
  const ptBuf = await crypto.subtle.decrypt({ name: "AES-GCM", iv }, key, ct);
  return new TextDecoder().decode(ptBuf);
}

function buildOnelapHeaders(
  path: string,
  query: Record<string, string>,
  uid = "0",
  token?: string,
  region = "1",
  contentType?: string,
): Record<string, string> {
  const ts = Math.floor(Date.now() / 1000).toString();
  const nonceBytes = crypto.getRandomValues(new Uint8Array(6));
  const nc = bytesToBase64(nonceBytes);

  const m: Record<string, string> = {
    nonce: nc,
    timestamp: ts,
  };
  for (const [k, v] of Object.entries(query)) {
    if (v !== "") {
      m[k] = v;
    }
  }
  const sortedQuery = Object.keys(m)
    .sort()
    .map((k) => `${k}=${m[k]}&`)
    .join("");
  const signStr = `${path}?${sortedQuery}key=${ONELAP_API_KEY}`;

  const h: Record<string, string> = {
    userid: String(uid),
    language: "en",
    "app-language": "en",
    "user-agent": ONELAP_USER_AGENT,
    version: ONELAP_APP_VERSION,
    "app-version": ONELAP_APP_VERSION,
    nonce: nc,
    sign: md5Hex(signStr),
    timestamp: ts,
    platform: ONELAP_PLATFORM_IOS,
    "app-name": "onelapfit",
    deviceid: crypto.randomUUID(),
    timezone: "UTC",
    accept: "*/*",
    "onelap-region": String(region || "1"),
  };
  if (token) {
    h.authorization = token;
  }
  if (contentType) {
    h["content-type"] = contentType;
  }
  return h;
}

function isTokenExpiredPayload(payload: Record<string, unknown>, httpStatus: number): boolean {
  if (httpStatus === 401 || httpStatus === 403) return true;
  const code = Number(payload.code ?? 0);
  if ([401, 403, 10001, 10002, 10003].includes(code)) return true;
  const msg = String(payload.message ?? payload.msg ?? "").toLowerCase();
  return code !== 200 && /token|login|expired|auth|unauthor/.test(msg);
}

async function onelapLogin(
  account: string,
  password: string,
): Promise<{ token: string; uid: string; region: string }> {
  const path = "/api/v1/app/login";
  const resp = await fetch(`${ONELAP_BASE}${path}`, {
    method: "POST",
    headers: buildOnelapHeaders(path, {}, "0", undefined, "1", "application/json"),
    body: JSON.stringify({
      account: account.trim(),
      password: md5Hex(password),
    }),
  });
  const payload = (await resp.json().catch(() => ({}))) as Record<string, unknown>;
  if (!resp.ok || Number(payload.code) !== 200) {
    const msg = String(payload.message ?? payload.msg ?? `HTTP ${resp.status}`);
    throw new Error(`OnelapFit login failed: ${msg}`);
  }
  const data = (payload.data ?? {}) as Record<string, unknown>;
  const userinfo = (data.userinfo ?? {}) as Record<string, unknown>;
  const token = String(data.token ?? "").trim();
  const uid = String(userinfo.uid ?? "").trim();
  const region = String(data.region ?? "1").trim() || "1";
  if (!token || !uid) {
    throw new Error("OnelapFit login response missing token or uid");
  }
  return { token, uid, region };
}

async function onelapListActivities(
  uid: string,
  token: string,
  region: string,
  startTimeSec: number,
): Promise<PendingActivity[]> {
  const path = "/api/v1/app/record/riding/list";
  const nowSec = Math.floor(Date.now() / 1000);
  const byKey = new Map<string, PendingActivity>();

  const fetchPage = async (page: number): Promise<Record<string, unknown>> => {
    const q: Record<string, string> = {
      data_type: "all",
      source: "all",
      start_time: String(Math.max(0, Math.floor(startTimeSec))),
      end_time: String(nowSec),
      p: String(page),
    };
    const qs = new URLSearchParams(q).toString();
    const resp = await fetch(`${ONELAP_BASE}${path}?${qs}`, {
      method: "GET",
      headers: buildOnelapHeaders(path, q, uid, token, region),
    });
    const payload = (await resp.json().catch(() => ({}))) as Record<string, unknown>;
    if (isTokenExpiredPayload(payload, resp.status)) {
      throw new OnelapTokenExpiredError(
        String(payload.message ?? payload.msg ?? "OnelapFit session expired"),
      );
    }
    if (!resp.ok || Number(payload.code) !== 200) {
      const msg = String(payload.message ?? payload.msg ?? `HTTP ${resp.status}`);
      throw new Error(`OnelapFit activity list failed: ${msg}`);
    }
    return (payload.data ?? {}) as Record<string, unknown>;
  };

  const collect = (data: Record<string, unknown>) => {
    const days = data.days;
    // OnelapFit serializes empty `days` as `[]` rather than `{}`
    if (!days || typeof days !== "object" || Array.isArray(days)) return;
    for (const dayVal of Object.values(days as Record<string, unknown>)) {
      if (!dayVal || typeof dayVal !== "object") continue;
      const info = (dayVal as Record<string, unknown>).info;
      if (!Array.isArray(info)) continue;
      for (const rawItem of info) {
        if (!rawItem || typeof rawItem !== "object") continue;
        const item = rawItem as Record<string, unknown>;
        const fileKey = String(item.fileKey ?? "").trim();
        const fileAddr = String(item.fileAddr ?? "").trim();
        if (!fileKey || !fileAddr) continue;
        const rawTime =
          Number(item.startTime ?? item.start_time ?? item.createTime ?? 0) || 0;
        const startedAtSec = rawTime > 1e12 ? Math.floor(rawTime / 1000) : Math.floor(rawTime);
        const fileName = fileKey.toLowerCase().endsWith(".fit")
          ? fileKey
          : `${fileKey}.fit`;
        if (!byKey.has(fileKey)) {
          byKey.set(fileKey, {
            file_key: fileKey,
            file_name: fileName,
            started_at_sec: startedAtSec,
            file_addr: fileAddr,
          });
        }
      }
    }
  };

  const first = await fetchPage(1);
  collect(first);
  const pageCount = Math.min(Math.max(Number(first.page_count ?? 1) || 1, 1), 5);
  for (let p = 2; p <= pageCount; p++) {
    const pageData = await fetchPage(p);
    collect(pageData);
  }

  return Array.from(byKey.values()).sort((a, b) => {
    if (b.started_at_sec !== a.started_at_sec) {
      return b.started_at_sec - a.started_at_sec;
    }
    return b.file_key.localeCompare(a.file_key);
  });
}

function cacheUserAddrs(userId: string, activities: PendingActivity[]) {
  const addrs = new Map<string, string>();
  for (const a of activities) {
    addrs.set(a.file_key, a.file_addr);
  }
  addrCache.set(userId, {
    expiresAt: Date.now() + CACHE_TTL_MS,
    addrs,
  });
}

function getCachedAddr(userId: string, fileKey: string): string | null {
  const entry = addrCache.get(userId);
  if (!entry) return null;
  if (Date.now() > entry.expiresAt) {
    addrCache.delete(userId);
    return null;
  }
  return entry.addrs.get(fileKey) ?? null;
}

async function downloadAndValidateFit(fileAddr: string): Promise<Uint8Array> {
  const parsed = new URL(fileAddr);
  if (parsed.protocol !== "https:") {
    throw new Error("Invalid FIT download protocol");
  }
  const resp = await fetch(parsed.toString(), {
    method: "GET",
    headers: { "User-Agent": ONELAP_USER_AGENT },
  });
  if (!resp.ok) {
    throw new Error(`FIT download failed with HTTP ${resp.status}`);
  }
  const contentLen = Number(resp.headers.get("content-length") ?? "0");
  if (contentLen > MAX_FIT_BYTES) {
    throw new Error("FIT file exceeds 10 MB limit");
  }
  const bytes = new Uint8Array(await resp.arrayBuffer());
  if (bytes.length > MAX_FIT_BYTES) {
    throw new Error("FIT file exceeds 10 MB limit");
  }
  if (bytes.length < 14) {
    throw new Error(`FIT file too short (${bytes.length} bytes)`);
  }
  const sig = String.fromCharCode(bytes[8], bytes[9], bytes[10], bytes[11]);
  if (sig !== ".FIT") {
    throw new Error(`Invalid FIT signature (${sig})`);
  }
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  const headerSize = bytes[0];
  const dataSize = view.getUint32(4, true);
  const expectedMin = headerSize + dataSize + 2;
  if (bytes.length < expectedMin) {
    throw new Error(`Truncated FIT file (${bytes.length} < ${expectedMin})`);
  }
  return bytes;
}

function formatStatusResponse(row: OnelapConnectionRow | null) {
  if (!row) {
    return {
      connected: false,
      account_label: null,
      region: null,
      auto_sync_enabled: true,
      last_sync_at: null,
      last_sync_status: null,
      last_sync_error: null,
      last_imported_count: 0,
      synced_count: 0,
    };
  }
  return {
    connected: true,
    account_label: row.account_label,
    region: row.onelap_region,
    auto_sync_enabled: row.auto_sync_enabled,
    last_sync_at: row.last_sync_at,
    last_sync_status: row.last_sync_status,
    last_sync_error: row.last_sync_error,
    last_imported_count: row.last_imported_count ?? 0,
    synced_count: (row.synced_file_keys ?? []).length,
  };
}

function clampDays(raw: unknown): number {
  const n = Number(raw ?? 14);
  if (!Number.isFinite(n)) return 14;
  return Math.min(Math.max(Math.floor(n), 1), 30);
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL") ?? "";
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
  if (!supabaseUrl || !serviceRoleKey) {
    return json({ error: "Supabase service environment missing" }, 500);
  }
  const tokenSecret = Deno.env.get("ONELAP_TOKEN_SECRET")?.trim() || serviceRoleKey;

  const authHeader = req.headers.get("authorization") ?? "";
  const jwt = authHeader.toLowerCase().startsWith("bearer ")
    ? authHeader.slice(7).trim()
    : "";
  if (!jwt) {
    return json({ error: "Missing authorization token" }, 401);
  }

  const admin = createClient(supabaseUrl, serviceRoleKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

  const { data: userData, error: userErr } = await admin.auth.getUser(jwt);
  if (userErr || !userData?.user) {
    return json({ error: "Unauthorized" }, 401);
  }
  const userId = userData.user.id;

  const url = new URL(req.url);
  const action = url.searchParams.get("action") ?? "status";

  const loadRow = async (): Promise<OnelapConnectionRow | null> => {
    const { data, error } = await admin
      .from("onelap_connections")
      .select(
        "user_id, account_label, onelap_uid, onelap_region, encrypted_token, synced_file_keys, auto_sync_enabled, last_sync_at, last_sync_status, last_sync_error, last_imported_count",
      )
      .eq("user_id", userId)
      .maybeSingle();
    if (error) throw error;
    return (data as OnelapConnectionRow | null) ?? null;
  };

  try {
    if (action === "status" && req.method === "GET") {
      const row = await loadRow();
      return json(formatStatusResponse(row));
    }

    if (action === "connect" && req.method === "POST") {
      const body = (await req.json().catch(() => ({}))) as Record<string, unknown>;
      const account = String(body.account ?? "").trim();
      const password = String(body.password ?? "");
      const autoSyncEnabled =
        body.auto_sync_enabled === undefined
          ? true
          : Boolean(body.auto_sync_enabled);

      if (!account || !password) {
        return json({ error: "Укажите логин (email) и пароль OnelapFit." }, 400);
      }

      const authRes = await onelapLogin(account, password);
      const encryptedToken = await encryptToken(authRes.token, tokenSecret);

      const existing = await loadRow();
      const preserveKeys =
        existing && existing.onelap_uid === authRes.uid
          ? (existing.synced_file_keys ?? [])
          : [];

      const { data: saved, error: upsertErr } = await admin
        .from("onelap_connections")
        .upsert(
          {
            user_id: userId,
            account_label: account,
            onelap_uid: authRes.uid,
            onelap_region: authRes.region,
            encrypted_token: encryptedToken,
            synced_file_keys: preserveKeys,
            auto_sync_enabled: autoSyncEnabled,
            last_sync_status: "ok",
            last_sync_error: null,
            updated_at: new Date().toISOString(),
          },
          { onConflict: "user_id" },
        )
        .select(
          "user_id, account_label, onelap_uid, onelap_region, encrypted_token, synced_file_keys, auto_sync_enabled, last_sync_at, last_sync_status, last_sync_error, last_imported_count",
        )
        .single();

      if (upsertErr) throw upsertErr;
      addrCache.delete(userId);
      return json(formatStatusResponse(saved as OnelapConnectionRow));
    }

    if (action === "disconnect" && req.method === "POST") {
      const { error: delErr } = await admin
        .from("onelap_connections")
        .delete()
        .eq("user_id", userId);
      if (delErr) throw delErr;
      addrCache.delete(userId);
      return json(formatStatusResponse(null));
    }

    if (action === "settings" && req.method === "POST") {
      const body = (await req.json().catch(() => ({}))) as Record<string, unknown>;
      const autoSyncEnabled = Boolean(body.auto_sync_enabled);
      const { data: updated, error: updErr } = await admin
        .from("onelap_connections")
        .update({
          auto_sync_enabled: autoSyncEnabled,
          updated_at: new Date().toISOString(),
        })
        .eq("user_id", userId)
        .select(
          "user_id, account_label, onelap_uid, onelap_region, encrypted_token, synced_file_keys, auto_sync_enabled, last_sync_at, last_sync_status, last_sync_error, last_imported_count",
        )
        .maybeSingle();
      if (updErr) throw updErr;
      return json(formatStatusResponse((updated as OnelapConnectionRow | null) ?? null));
    }

    if (action === "pending" && req.method === "POST") {
      const row = await loadRow();
      if (!row) {
        return json({ error: "OnelapFit аккаунт не подключён." }, 404);
      }
      const body = (await req.json().catch(() => ({}))) as Record<string, unknown>;
      const days = clampDays(body.days);
      const includeSynced = Boolean(body.include_synced);
      const startTimeSec = Math.floor(Date.now() / 1000) - days * 86400;

      const onelapToken = await decryptToken(row.encrypted_token, tokenSecret);
      try {
        const activities = await onelapListActivities(
          row.onelap_uid,
          onelapToken,
          row.onelap_region,
          startTimeSec,
        );
        cacheUserAddrs(userId, activities);

        const syncedSet = new Set(row.synced_file_keys ?? []);
        const pending = (
          includeSynced
            ? activities
            : activities.filter((a) => !syncedSet.has(a.file_key))
        ).map((a) => ({
          file_key: a.file_key,
          file_name: a.file_name,
          started_at_sec: a.started_at_sec,
        }));

        return json({
          total_in_window: activities.length,
          pending,
          synced_count: syncedSet.size,
        });
      } catch (err) {
        if (err instanceof OnelapTokenExpiredError) {
          await admin
            .from("onelap_connections")
            .update({
              last_sync_status: "token_expired",
              last_sync_error: "Сессия OnelapFit истекла. Подключите аккаунт повторно.",
              updated_at: new Date().toISOString(),
            })
            .eq("user_id", userId);
          return json(
            {
              error: "onelap_token_expired",
              needs_reauth: true,
              message: "Сессия OnelapFit истекла. Введите пароль повторно.",
            },
            401,
          );
        }
        throw err;
      }
    }

    if (action === "download" && req.method === "POST") {
      const row = await loadRow();
      if (!row) {
        return json({ error: "OnelapFit аккаунт не подключён." }, 404);
      }
      const body = (await req.json().catch(() => ({}))) as Record<string, unknown>;
      const fileKey = String(body.file_key ?? "").trim();
      const days = clampDays(body.days);
      if (!fileKey) {
        return json({ error: "Missing file_key" }, 400);
      }

      let fileAddr = getCachedAddr(userId, fileKey);
      if (!fileAddr) {
        const startTimeSec = Math.floor(Date.now() / 1000) - days * 86400;
        const onelapToken = await decryptToken(row.encrypted_token, tokenSecret);
        try {
          const activities = await onelapListActivities(
            row.onelap_uid,
            onelapToken,
            row.onelap_region,
            startTimeSec,
          );
          cacheUserAddrs(userId, activities);
          fileAddr = getCachedAddr(userId, fileKey);
        } catch (err) {
          if (err instanceof OnelapTokenExpiredError) {
            await admin
              .from("onelap_connections")
              .update({
                last_sync_status: "token_expired",
                last_sync_error: "Сессия OnelapFit истекла. Подключите аккаунт повторно.",
                updated_at: new Date().toISOString(),
              })
              .eq("user_id", userId);
            return json(
              {
                error: "onelap_token_expired",
                needs_reauth: true,
                message: "Сессия OnelapFit истекла. Введите пароль повторно.",
              },
              401,
            );
          }
          throw err;
        }
      }

      if (!fileAddr) {
        return json({ error: "Трек с таким file_key не найден в OnelapFit." }, 404);
      }

      const bytes = await downloadAndValidateFit(fileAddr);
      return new Response(bytes, {
        status: 200,
        headers: {
          ...corsHeaders,
          "Content-Type": "application/octet-stream",
          "X-Onelap-File-Key": fileKey,
        },
      });
    }

    if (action === "mark_synced" && req.method === "POST") {
      const row = await loadRow();
      if (!row) {
        return json({ error: "OnelapFit аккаунт не подключён." }, 404);
      }
      const body = (await req.json().catch(() => ({}))) as Record<string, unknown>;
      const rawKeys = Array.isArray(body.file_keys) ? body.file_keys : [];
      const newKeys = rawKeys
        .map((k) => String(k ?? "").trim())
        .filter((k) => k.length > 0);
      const importedCount = Math.max(0, Math.floor(Number(body.imported_count ?? 0) || 0));
      const rawStatus = String(body.status ?? "ok");
      const status = ["ok", "error", "token_expired"].includes(rawStatus)
        ? rawStatus
        : "ok";
      const errMsg =
        body.error_message === null || body.error_message === undefined
          ? null
          : String(body.error_message).slice(0, 500);

      const merged = [...(row.synced_file_keys ?? [])];
      const seen = new Set(merged);
      for (const k of newKeys) {
        if (!seen.has(k)) {
          seen.add(k);
          merged.push(k);
        }
      }
      const trimmed =
        merged.length > MAX_SYNCED_KEYS
          ? merged.slice(merged.length - MAX_SYNCED_KEYS)
          : merged;

      const { data: updated, error: updErr } = await admin
        .from("onelap_connections")
        .update({
          synced_file_keys: trimmed,
          last_sync_at: new Date().toISOString(),
          last_sync_status: status,
          last_sync_error: errMsg,
          last_imported_count: importedCount,
          updated_at: new Date().toISOString(),
        })
        .eq("user_id", userId)
        .select(
          "user_id, account_label, onelap_uid, onelap_region, encrypted_token, synced_file_keys, auto_sync_enabled, last_sync_at, last_sync_status, last_sync_error, last_imported_count",
        )
        .single();

      if (updErr) throw updErr;
      return json(formatStatusResponse(updated as OnelapConnectionRow));
    }

    return json({ error: `Unsupported action: ${action}` }, 400);
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err);
    return json({ error: message }, 500);
  }
});
