import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";

const corsHeaders: Record<string, string> = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
  "Access-Control-Expose-Headers": "X-Dodofo-File-Ext, X-Dodofo-File-Name",
};

const DODOFO_ORIGIN = "https://dodofo.ru";
const DODOFO_API_BASE = "https://dodofo.ru/api/v1";
const DODOFO_USER_AGENT =
  "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";

const MAX_TRACK_BYTES = 10 * 1024 * 1024;
const MAX_SYNCED_IDS = 500;
const PAGE_SIZE = 20;
const MAX_PAGES = 5;

type CookieJar = Record<string, string>;

interface DodofoConnectionRow {
  user_id: string;
  account_label: string;
  dodofo_user_id: string;
  encrypted_cookies: string;
  synced_activity_ids: string[] | null;
  auto_sync_enabled: boolean;
  last_sync_at: string | null;
  last_sync_status: string | null;
  last_sync_error: string | null;
  last_imported_count: number;
}

interface DodofoActivityItem {
  activity_id: string;
  name: string;
  started_at: string;
  file_name: string;
}

class DodofoSessionExpiredError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "DodofoSessionExpiredError";
  }
}

class DodofoCaptchaRequiredError extends Error {
  captchaToken: string;
  captchaQuestion: string;

  constructor(message: string, captchaToken: string, captchaQuestion: string) {
    super(message);
    this.name = "DodofoCaptchaRequiredError";
    this.captchaToken = captchaToken;
    this.captchaQuestion = captchaQuestion;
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

async function deriveAesKey(secretBase: string): Promise<CryptoKey> {
  const material = new TextEncoder().encode(`velasso-dodofo-v1:${secretBase}`);
  const digest = await crypto.subtle.digest("SHA-256", material);
  return crypto.subtle.importKey(
    "raw",
    digest,
    { name: "AES-GCM" },
    false,
    ["encrypt", "decrypt"],
  );
}

async function encryptCookies(
  jar: CookieJar,
  secretBase: string,
): Promise<string> {
  const key = await deriveAesKey(secretBase);
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const pt = new TextEncoder().encode(JSON.stringify(jar));
  const ctBuf = await crypto.subtle.encrypt({ name: "AES-GCM", iv }, key, pt);
  return `v1:${bytesToBase64(iv)}:${bytesToBase64(new Uint8Array(ctBuf))}`;
}

async function decryptCookies(
  encoded: string,
  secretBase: string,
): Promise<CookieJar> {
  const parts = encoded.split(":");
  if (parts.length !== 3 || parts[0] !== "v1") {
    throw new Error("Invalid encrypted cookie format");
  }
  const key = await deriveAesKey(secretBase);
  const iv = base64ToBytes(parts[1]);
  const ct = base64ToBytes(parts[2]);
  const ptBuf = await crypto.subtle.decrypt({ name: "AES-GCM", iv }, key, ct);
  const parsed = JSON.parse(new TextDecoder().decode(ptBuf));
  if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
    throw new Error("Corrupted Dodofo cookie payload");
  }
  const jar: CookieJar = {};
  for (const [k, v] of Object.entries(parsed as Record<string, unknown>)) {
    if (typeof v === "string" && v.length > 0) {
      jar[k] = v;
    }
  }
  return jar;
}

function getSetCookieHeaders(headers: Headers): string[] {
  const withGetSetCookie = headers as Headers & {
    getSetCookie?: () => string[];
  };
  if (typeof withGetSetCookie.getSetCookie === "function") {
    return withGetSetCookie.getSetCookie();
  }
  const raw = headers.get("set-cookie");
  if (!raw) return [];
  // Split comma-joined Set-Cookie values while ignoring Expires weekday commas (e.g. "Thu, 17 Dec ...")
  return raw.split(/,(?=\s*[^;=,\s]+=[^;]*)/g);
}

function mergeSetCookies(jar: CookieJar, headers: Headers): boolean {
  const setCookies = getSetCookieHeaders(headers);
  let changed = false;
  for (const line of setCookies) {
    const parts = line.split(";");
    const first = (parts[0] ?? "").trim();
    const eq = first.indexOf("=");
    if (eq <= 0) continue;
    const name = first.slice(0, eq).trim();
    const value = first.slice(eq + 1).trim();
    const attrs = parts.slice(1).map((a) => a.trim().toLowerCase());
    const expired =
      value.length === 0 ||
      attrs.some((a) => a === "max-age=0" || a.startsWith("max-age=-"));
    if (expired) {
      if (name in jar) {
        delete jar[name];
        changed = true;
      }
    } else if (jar[name] !== value) {
      jar[name] = value;
      changed = true;
    }
  }
  return changed;
}

function serializeCookieHeader(jar: CookieJar): string {
  return Object.entries(jar)
    .map(([k, v]) => `${k}=${v}`)
    .join("; ");
}

function buildDodofoHeaders(
  jar?: CookieJar,
  extra?: Record<string, string>,
): Record<string, string> {
  const h: Record<string, string> = {
    Origin: DODOFO_ORIGIN,
    Referer: `${DODOFO_ORIGIN}/`,
    "User-Agent": DODOFO_USER_AGENT,
    Accept: "application/json, text/plain, */*",
    ...extra,
  };
  if (jar && Object.keys(jar).length > 0) {
    h.Cookie = serializeCookieHeader(jar);
  }
  return h;
}

async function fetchDodofoCaptcha(): Promise<{
  token: string;
  question: string;
}> {
  const resp = await fetch(`${DODOFO_API_BASE}/captcha`, {
    method: "GET",
    headers: buildDodofoHeaders(),
  });
  const payload = (await resp.json().catch(() => ({}))) as Record<string, unknown>;
  const token = String(payload.token ?? "").trim();
  const question = String(payload.question ?? "").trim();
  if (!resp.ok || !token || !question) {
    throw new Error("Не удалось загрузить проверочный вопрос Dodofo.");
  }
  return { token, question };
}

async function dodofoLogin(
  email: string,
  password: string,
  captchaToken?: string,
  captchaAnswer?: string,
): Promise<{ jar: CookieJar; dodofoUserId: string; accountLabel: string }> {
  const body: Record<string, unknown> = {
    email: email.trim(),
    password,
  };
  if (captchaToken && captchaAnswer) {
    body.captcha_token = captchaToken.trim();
    body.captcha_answer = captchaAnswer.trim();
  }

  const resp = await fetch(`${DODOFO_API_BASE}/auth/login`, {
    method: "POST",
    headers: buildDodofoHeaders(undefined, {
      "Content-Type": "application/json",
    }),
    body: JSON.stringify(body),
  });

  const payload = (await resp.json().catch(() => ({}))) as Record<string, unknown>;
  if (!resp.ok) {
    const detail = String(
      payload.detail ?? payload.message ?? `Ошибка входа Dodofo (HTTP ${resp.status})`,
    );
    if (payload.captcha_required === true) {
      const cap = await fetchDodofoCaptcha();
      throw new DodofoCaptchaRequiredError(detail, cap.token, cap.question);
    }
    throw new Error(detail);
  }

  const jar: CookieJar = {};
  mergeSetCookies(jar, resp.headers);
  if (Object.keys(jar).length === 0) {
    throw new Error("Dodofo не вернул cookie сессии при входе.");
  }

  const userObj =
    payload.user && typeof payload.user === "object"
      ? (payload.user as Record<string, unknown>)
      : payload;
  const dodofoUserId = String(
    userObj.id ?? userObj.user_id ?? email.trim(),
  ).trim();
  const accountLabel = String(
    userObj.email ?? userObj.username ?? userObj.name ?? email.trim(),
  ).trim();

  return { jar, dodofoUserId, accountLabel };
}

async function dodofoAuthedFetch(
  url: string,
  init: RequestInit,
  jar: CookieJar,
  onCookiesUpdated: (updatedJar: CookieJar) => Promise<void>,
): Promise<Response> {
  const sendOnce = async () => {
    const baseHeaders = buildDodofoHeaders(
      jar,
      init.headers as Record<string, string> | undefined,
    );
    return await fetch(url, {
      ...init,
      headers: baseHeaders,
    });
  };

  let resp = await sendOnce();
  if (mergeSetCookies(jar, resp.headers)) {
    await onCookiesUpdated(jar);
  }

  if (resp.status !== 401) {
    return resp;
  }

  const refreshResp = await fetch(`${DODOFO_API_BASE}/auth/refresh`, {
    method: "POST",
    headers: buildDodofoHeaders(jar, {
      "Content-Type": "application/json",
    }),
  });
  const refreshUpdated = mergeSetCookies(jar, refreshResp.headers);
  if (!refreshResp.ok || (!refreshUpdated && Object.keys(jar).length === 0)) {
    throw new DodofoSessionExpiredError(
      "Сессия Dodofo истекла. Подключите аккаунт повторно.",
    );
  }
  if (refreshUpdated) {
    await onCookiesUpdated(jar);
  }

  resp = await sendOnce();
  if (mergeSetCookies(jar, resp.headers)) {
    await onCookiesUpdated(jar);
  }
  if (resp.status === 401) {
    throw new DodofoSessionExpiredError(
      "Сессия Dodofo истекла. Подключите аккаунт повторно.",
    );
  }
  return resp;
}

function formatUtcDate(date: Date): string {
  return date.toISOString().slice(0, 10);
}

async function dodofoListCyclingActivities(
  jar: CookieJar,
  days: number,
  onCookiesUpdated: (updatedJar: CookieJar) => Promise<void>,
): Promise<DodofoActivityItem[]> {
  const now = new Date();
  const fromDate = new Date(now.getTime() - days * 86400 * 1000);
  const toDate = new Date(now.getTime() + 86400 * 1000);
  const fromStr = formatUtcDate(fromDate);
  const toStr = formatUtcDate(toDate);

  const byId = new Map<string, DodofoActivityItem>();

  for (let page = 1; page <= MAX_PAGES; page++) {
    const qs = new URLSearchParams({
      from: fromStr,
      to: toStr,
      sports: "ride",
      page: String(page),
    }).toString();

    const resp = await dodofoAuthedFetch(
      `${DODOFO_API_BASE}/activities?${qs}`,
      { method: "GET" },
      jar,
      onCookiesUpdated,
    );

    const payload = (await resp.json().catch(() => ({}))) as Record<string, unknown>;
    if (!resp.ok) {
      throw new Error(
        String(
          payload.detail ??
            payload.message ??
            `Ошибка загрузки списка Dodofo (HTTP ${resp.status})`,
        ),
      );
    }

    const list = Array.isArray(payload.activities) ? payload.activities : [];
    for (const rawItem of list) {
      if (!rawItem || typeof rawItem !== "object") continue;
      const item = rawItem as Record<string, unknown>;
      const idNum = item.id;
      const activityId = idNum != null ? String(idNum).trim() : "";
      if (!/^\d+$/.test(activityId)) continue;

      const sportType = String(item.sport_type ?? "ride");
      if (sportType !== "ride" && sportType !== "ebike") continue;

      const status = item.status != null ? String(item.status) : null;
      if (status && status !== "ready") continue;

      const name = String(item.name ?? "").trim();
      const startedAt = String(item.started_at ?? "").trim();
      const mergedFrom = Number(item.merged_from ?? 0) || 0;
      const rawFormat = String(item.format ?? "gpx").toLowerCase();
      const ext = mergedFrom >= 2 || rawFormat === "fit" ? "fit" : "gpx";

      if (!byId.has(activityId)) {
        byId.set(activityId, {
          activity_id: activityId,
          name,
          started_at: startedAt,
          file_name: `dodofo_${activityId}.${ext}`,
        });
      }
    }

    const hasMore = payload.has_more;
    if (hasMore === false || (hasMore !== true && list.length < PAGE_SIZE)) {
      break;
    }
  }

  return Array.from(byId.values()).sort((a, b) => {
    const cmp = b.started_at.localeCompare(a.started_at);
    if (cmp !== 0) return cmp;
    return Number(b.activity_id) - Number(a.activity_id);
  });
}

function isValidFitBytes(bytes: Uint8Array): boolean {
  if (bytes.length < 14) return false;
  const sig = String.fromCharCode(bytes[8], bytes[9], bytes[10], bytes[11]);
  if (sig !== ".FIT") return false;
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  const headerSize = bytes[0];
  const dataSize = view.getUint32(4, true);
  return bytes.length >= headerSize + dataSize + 2;
}

function isLikelyGpxBytes(bytes: Uint8Array): boolean {
  if (bytes.length < 20) return false;
  const head = new TextDecoder().decode(bytes.subarray(0, Math.min(512, bytes.length)));
  return head.toLowerCase().includes("<gpx");
}

async function readTrackResponse(resp: Response): Promise<Uint8Array> {
  const contentLen = Number(resp.headers.get("content-length") ?? "0");
  if (contentLen > MAX_TRACK_BYTES) {
    throw new Error("Файл трека превышает лимит 10 МБ.");
  }
  const bytes = new Uint8Array(await resp.arrayBuffer());
  if (bytes.length > MAX_TRACK_BYTES) {
    throw new Error("Файл трека превышает лимит 10 МБ.");
  }
  return bytes;
}

async function dodofoDownloadTrack(
  jar: CookieJar,
  activityId: string,
  onCookiesUpdated: (updatedJar: CookieJar) => Promise<void>,
): Promise<{ bytes: Uint8Array; ext: "fit" | "gpx" }> {
  if (!/^\d+$/.test(activityId)) {
    throw new Error("Некорректный ID тренировки Dodofo.");
  }

  const origResp = await dodofoAuthedFetch(
    `${DODOFO_API_BASE}/activities/${activityId}/gpx?source=original`,
    {
      method: "GET",
      headers: { Accept: "*/*" },
    },
    jar,
    onCookiesUpdated,
  );

  if (origResp.ok) {
    const origBytes = await readTrackResponse(origResp);
    if (isValidFitBytes(origBytes)) {
      return { bytes: origBytes, ext: "fit" };
    }
    if (isLikelyGpxBytes(origBytes)) {
      return { bytes: origBytes, ext: "gpx" };
    }
  }

  const gpxResp = await dodofoAuthedFetch(
    `${DODOFO_API_BASE}/activities/${activityId}/gpx`,
    {
      method: "GET",
      headers: { Accept: "application/gpx+xml, application/xml, */*" },
    },
    jar,
    onCookiesUpdated,
  );
  if (!gpxResp.ok) {
    throw new Error(
      `Не удалось скачать трек Dodofo #${activityId} (HTTP ${gpxResp.status}).`,
    );
  }
  const gpxBytes = await readTrackResponse(gpxResp);
  if (!isLikelyGpxBytes(gpxBytes)) {
    throw new Error(`Трек Dodofo #${activityId} не содержит валидный GPX/FIT.`);
  }
  return { bytes: gpxBytes, ext: "gpx" };
}

function formatStatusResponse(row: DodofoConnectionRow | null) {
  if (!row) {
    return {
      connected: false,
      account_label: null,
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
    auto_sync_enabled: row.auto_sync_enabled,
    last_sync_at: row.last_sync_at,
    last_sync_status: row.last_sync_status,
    last_sync_error: row.last_sync_error,
    last_imported_count: row.last_imported_count ?? 0,
    synced_count: (row.synced_activity_ids ?? []).length,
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
  const tokenSecret =
    Deno.env.get("DODOFO_TOKEN_SECRET")?.trim() || serviceRoleKey;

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

  const loadRow = async (): Promise<DodofoConnectionRow | null> => {
    const { data, error } = await admin
      .from("dodofo_connections")
      .select(
        "user_id, account_label, dodofo_user_id, encrypted_cookies, synced_activity_ids, auto_sync_enabled, last_sync_at, last_sync_status, last_sync_error, last_imported_count",
      )
      .eq("user_id", userId)
      .maybeSingle();
    if (error) throw error;
    return (data as DodofoConnectionRow | null) ?? null;
  };

  const persistUpdatedJar = async (updatedJar: CookieJar) => {
    const encrypted = await encryptCookies(updatedJar, tokenSecret);
    await admin
      .from("dodofo_connections")
      .update({
        encrypted_cookies: encrypted,
        updated_at: new Date().toISOString(),
      })
      .eq("user_id", userId);
  };

  try {
    if (action === "status" && req.method === "GET") {
      const row = await loadRow();
      return json(formatStatusResponse(row));
    }

    if (action === "connect" && req.method === "POST") {
      const body = (await req.json().catch(() => ({}))) as Record<string, unknown>;
      const email = String(body.email ?? "").trim();
      const password = String(body.password ?? "");
      const captchaToken =
        body.captcha_token != null ? String(body.captcha_token) : undefined;
      const captchaAnswer =
        body.captcha_answer != null ? String(body.captcha_answer) : undefined;
      const autoSyncEnabled =
        body.auto_sync_enabled === undefined
          ? true
          : Boolean(body.auto_sync_enabled);

      if (!email || !password) {
        return json({ error: "Укажите email и пароль Dodofo." }, 400);
      }

      try {
        const authRes = await dodofoLogin(
          email,
          password,
          captchaToken,
          captchaAnswer,
        );
        const encryptedCookies = await encryptCookies(authRes.jar, tokenSecret);

        const existing = await loadRow();
        const preserveIds =
          existing && existing.dodofo_user_id === authRes.dodofoUserId
            ? (existing.synced_activity_ids ?? [])
            : [];

        const { data: saved, error: upsertErr } = await admin
          .from("dodofo_connections")
          .upsert(
            {
              user_id: userId,
              account_label: authRes.accountLabel,
              dodofo_user_id: authRes.dodofoUserId,
              encrypted_cookies: encryptedCookies,
              synced_activity_ids: preserveIds,
              auto_sync_enabled: autoSyncEnabled,
              last_sync_status: "ok",
              last_sync_error: null,
              updated_at: new Date().toISOString(),
            },
            { onConflict: "user_id" },
          )
          .select(
            "user_id, account_label, dodofo_user_id, encrypted_cookies, synced_activity_ids, auto_sync_enabled, last_sync_at, last_sync_status, last_sync_error, last_imported_count",
          )
          .single();

        if (upsertErr) throw upsertErr;
        return json(formatStatusResponse(saved as DodofoConnectionRow));
      } catch (err) {
        if (err instanceof DodofoCaptchaRequiredError) {
          return json(
            {
              error: "dodofo_captcha_required",
              captcha_required: true,
              captcha_token: err.captchaToken,
              captcha_question: err.captchaQuestion,
              message: err.message,
            },
            428,
          );
        }
        throw err;
      }
    }

    if (action === "disconnect" && req.method === "POST") {
      const { error: delErr } = await admin
        .from("dodofo_connections")
        .delete()
        .eq("user_id", userId);
      if (delErr) throw delErr;
      return json(formatStatusResponse(null));
    }

    if (action === "settings" && req.method === "POST") {
      const body = (await req.json().catch(() => ({}))) as Record<string, unknown>;
      const autoSyncEnabled = Boolean(body.auto_sync_enabled);
      const { data: updated, error: updErr } = await admin
        .from("dodofo_connections")
        .update({
          auto_sync_enabled: autoSyncEnabled,
          updated_at: new Date().toISOString(),
        })
        .eq("user_id", userId)
        .select(
          "user_id, account_label, dodofo_user_id, encrypted_cookies, synced_activity_ids, auto_sync_enabled, last_sync_at, last_sync_status, last_sync_error, last_imported_count",
        )
        .maybeSingle();
      if (updErr) throw updErr;
      return json(
        formatStatusResponse((updated as DodofoConnectionRow | null) ?? null),
      );
    }

    if (action === "pending" && req.method === "POST") {
      const row = await loadRow();
      if (!row) {
        return json({ error: "Аккаунт Dodofo не подключён." }, 404);
      }
      const body = (await req.json().catch(() => ({}))) as Record<string, unknown>;
      const days = clampDays(body.days);
      const includeSynced = Boolean(body.include_synced);

      const jar = await decryptCookies(row.encrypted_cookies, tokenSecret);
      try {
        const activities = await dodofoListCyclingActivities(
          jar,
          days,
          persistUpdatedJar,
        );
        const syncedSet = new Set(row.synced_activity_ids ?? []);
        const pending = includeSynced
          ? activities
          : activities.filter((a) => !syncedSet.has(a.activity_id));

        return json({
          total_in_window: activities.length,
          pending,
          synced_count: syncedSet.size,
        });
      } catch (err) {
        if (err instanceof DodofoSessionExpiredError) {
          await admin
            .from("dodofo_connections")
            .update({
              last_sync_status: "token_expired",
              last_sync_error: err.message,
              updated_at: new Date().toISOString(),
            })
            .eq("user_id", userId);
          return json(
            {
              error: "dodofo_token_expired",
              needs_reauth: true,
              message: err.message,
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
        return json({ error: "Аккаунт Dodofo не подключён." }, 404);
      }
      const body = (await req.json().catch(() => ({}))) as Record<string, unknown>;
      const activityId = String(body.activity_id ?? "").trim();
      if (!/^\d+$/.test(activityId)) {
        return json({ error: "Некорректный activity_id" }, 400);
      }

      const jar = await decryptCookies(row.encrypted_cookies, tokenSecret);
      try {
        const track = await dodofoDownloadTrack(
          jar,
          activityId,
          persistUpdatedJar,
        );
        const fileName = `dodofo_${activityId}.${track.ext}`;
        return new Response(track.bytes, {
          status: 200,
          headers: {
            ...corsHeaders,
            "Content-Type": "application/octet-stream",
            "X-Dodofo-File-Ext": track.ext,
            "X-Dodofo-File-Name": fileName,
          },
        });
      } catch (err) {
        if (err instanceof DodofoSessionExpiredError) {
          await admin
            .from("dodofo_connections")
            .update({
              last_sync_status: "token_expired",
              last_sync_error: err.message,
              updated_at: new Date().toISOString(),
            })
            .eq("user_id", userId);
          return json(
            {
              error: "dodofo_token_expired",
              needs_reauth: true,
              message: err.message,
            },
            401,
          );
        }
        throw err;
      }
    }

    if (action === "mark_synced" && req.method === "POST") {
      const row = await loadRow();
      if (!row) {
        return json({ error: "Аккаунт Dodofo не подключён." }, 404);
      }
      const body = (await req.json().catch(() => ({}))) as Record<string, unknown>;
      const rawIds = Array.isArray(body.activity_ids) ? body.activity_ids : [];
      const newIds = rawIds
        .map((id) => String(id ?? "").trim())
        .filter((id) => /^\d+$/.test(id));
      const importedCount = Math.max(
        0,
        Math.floor(Number(body.imported_count ?? 0) || 0),
      );
      const rawStatus = String(body.status ?? "ok");
      const status = ["ok", "error", "token_expired"].includes(rawStatus)
        ? rawStatus
        : "ok";
      const errMsg =
        body.error_message === null || body.error_message === undefined
          ? null
          : String(body.error_message).slice(0, 500);

      const merged = [...(row.synced_activity_ids ?? [])];
      const seen = new Set(merged);
      for (const id of newIds) {
        if (!seen.has(id)) {
          seen.add(id);
          merged.push(id);
        }
      }
      const trimmed =
        merged.length > MAX_SYNCED_IDS
          ? merged.slice(merged.length - MAX_SYNCED_IDS)
          : merged;

      const { data: updated, error: updErr } = await admin
        .from("dodofo_connections")
        .update({
          synced_activity_ids: trimmed,
          last_sync_at: new Date().toISOString(),
          last_sync_status: status,
          last_sync_error: errMsg,
          last_imported_count: importedCount,
          updated_at: new Date().toISOString(),
        })
        .eq("user_id", userId)
        .select(
          "user_id, account_label, dodofo_user_id, encrypted_cookies, synced_activity_ids, auto_sync_enabled, last_sync_at, last_sync_status, last_sync_error, last_imported_count",
        )
        .single();

      if (updErr) throw updErr;
      return json(formatStatusResponse(updated as DodofoConnectionRow));
    }

    return json({ error: `Unsupported action: ${action}` }, 400);
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err);
    return json({ error: message }, 500);
  }
});
