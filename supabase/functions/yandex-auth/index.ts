import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";

const corsHeaders: Record<string, string> = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "GET, OPTIONS",
};

const DEFAULT_REDIRECT = "https://tekkerr.github.io/velasso/";
const ALLOWED_REDIRECT_PREFIXES = [
  "https://tekkerr.github.io/velasso",
  "http://localhost",
  "http://127.0.0.1",
  "velasso://auth-callback",
];

function json(data: unknown, status = 200): Response {
  return new Response(JSON.stringify(data), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

function htmlPage(title: string, message: string, backUrl: string, status = 200): Response {
  const safeBack = sanitizeRedirectUrl(backUrl);
  const body = `<!DOCTYPE html>
<html lang="ru">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <title>${escapeHtml(title)}</title>
  <style>
    body { font-family: system-ui, -apple-system, sans-serif; background: #F8FAFC; color: #0F172A; display: flex; align-items: center; justify-content: center; min-height: 100vh; margin: 0; padding: 20px; }
    .card { background: #FFFFFF; border: 1px solid #E2E8F0; border-radius: 16px; max-width: 420px; padding: 24px; box-shadow: 0 4px 16px rgba(15,23,42,.06); }
    h1 { font-size: 20px; margin: 0 0 10px; }
    p { font-size: 14px; line-height: 1.5; color: #475569; margin: 0 0 18px; }
    a { display: inline-block; background: #059669; color: #FFFFFF; text-decoration: none; font-weight: 600; padding: 10px 16px; border-radius: 10px; font-size: 14px; }
  </style>
</head>
<body>
  <div class="card">
    <h1>${escapeHtml(title)}</h1>
    <p>${escapeHtml(message)}</p>
    <a href="${escapeHtml(safeBack)}">Вернуться в Velasso</a>
  </div>
</body>
</html>`;
  return new Response(body, {
    status,
    headers: { "Content-Type": "text/html; charset=utf-8" },
  });
}

function escapeHtml(value: string): string {
  return value
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;");
}

function sanitizeRedirectUrl(raw: string | null): string {
  if (!raw) return DEFAULT_REDIRECT;
  const trimmed = raw.trim();
  for (const prefix of ALLOWED_REDIRECT_PREFIXES) {
    if (trimmed.startsWith(prefix)) {
      return trimmed;
    }
  }
  return DEFAULT_REDIRECT;
}

function randomStateToken(): string {
  const bytes = new Uint8Array(24);
  crypto.getRandomValues(bytes);
  return btoa(String.fromCharCode(...bytes))
    .replace(/\+/g, "-")
    .replace(/\//g, "_")
    .replace(/=+$/g, "");
}

function appendQueryParams(
  baseUrl: string,
  params: Record<string, string>,
): string {
  const url = new URL(baseUrl);
  for (const [k, v] of Object.entries(params)) {
    url.searchParams.set(k, v);
  }
  return url.toString();
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  const url = new URL(req.url);
  const action = url.searchParams.get("action") ?? "status";

  const supabaseUrl = Deno.env.get("SUPABASE_URL") ?? "";
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
  const clientId = Deno.env.get("YANDEX_CLIENT_ID")?.trim() ?? "";
  const clientSecret = Deno.env.get("YANDEX_CLIENT_SECRET")?.trim() ?? "";
  const isConfigured = clientId.length > 0 && clientSecret.length > 0;

  if (action === "status") {
    return json({ configured: isConfigured });
  }

  if (!supabaseUrl || !serviceRoleKey) {
    return json({ error: "Supabase environment missing" }, 500);
  }

  const admin = createClient(supabaseUrl, serviceRoleKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

  const callbackUri = `${supabaseUrl}/functions/v1/yandex-auth?action=callback`;

  if (action === "start") {
    const redirectTo = sanitizeRedirectUrl(url.searchParams.get("redirect_to"));
    if (!isConfigured) {
      return htmlPage(
        "Яндекс ID не настроен",
        "Добавьте секреты YANDEX_CLIENT_ID и YANDEX_CLIENT_SECRET в настройках Supabase Edge Functions, чтобы включить вход через Яндекс ID.",
        redirectTo,
        503,
      );
    }

    const state = randomStateToken();
    await admin
      .from("auth_sessions")
      .delete()
      .lt("expires_at", new Date().toISOString());

    const { error: insertErr } = await admin.from("auth_sessions").insert({
      provider: "yandex",
      state_token: state,
      redirect_url: redirectTo,
      status: "pending",
    });

    if (insertErr) {
      return htmlPage(
        "Ошибка запуска входа",
        "Не удалось создать сессию авторизации. Попробуйте ещё раз.",
        redirectTo,
        500,
      );
    }

    const yandexAuthUrl = new URL("https://oauth.yandex.ru/authorize");
    yandexAuthUrl.searchParams.set("response_type", "code");
    yandexAuthUrl.searchParams.set("client_id", clientId);
    yandexAuthUrl.searchParams.set("redirect_uri", callbackUri);
    yandexAuthUrl.searchParams.set("state", state);
    yandexAuthUrl.searchParams.set("scope", "login:email login:info");

    return Response.redirect(yandexAuthUrl.toString(), 302);
  }

  if (action === "callback") {
    const code = url.searchParams.get("code")?.trim() ?? "";
    const state = url.searchParams.get("state")?.trim() ?? "";

    if (!isConfigured || !code || !state) {
      return htmlPage(
        "Вход отменён",
        "Яндекс не вернул код подтверждения или вход был отменён пользователем.",
        DEFAULT_REDIRECT,
        400,
      );
    }

    const { data: sessionRow } = await admin
      .from("auth_sessions")
      .update({ status: "expired" })
      .eq("provider", "yandex")
      .eq("state_token", state)
      .eq("status", "pending")
      .select("redirect_url, expires_at")
      .maybeSingle();

    const targetRedirect = sanitizeRedirectUrl(sessionRow?.redirect_url ?? null);
    if (
      !sessionRow ||
      new Date(sessionRow.expires_at).getTime() <= Date.now()
    ) {
      return htmlPage(
        "Сессия устарела",
        "Ссылка входа через Яндекс ID истекла. Вернитесь в Velasso и попробуйте снова.",
        targetRedirect,
        400,
      );
    }

    const tokenResp = await fetch("https://oauth.yandex.ru/token", {
      method: "POST",
      headers: { "Content-Type": "application/x-www-form-urlencoded" },
      body: new URLSearchParams({
        grant_type: "authorization_code",
        code,
        client_id: clientId,
        client_secret: clientSecret,
      }),
    });

    const tokenJson = await tokenResp.json().catch(() => ({}));
    const accessToken = tokenJson?.access_token as string | undefined;
    if (!tokenResp.ok || !accessToken) {
      return htmlPage(
        "Ошибка Яндекс OAuth",
        "Не удалось обменять код авторизации на токен Яндекса.",
        targetRedirect,
        502,
      );
    }

    const infoResp = await fetch("https://login.yandex.ru/info?format=json", {
      headers: { Authorization: `OAuth ${accessToken}` },
    });
    const info = await infoResp.json().catch(() => ({}));
    const yandexId = typeof info?.id === "string" ? info.id.trim() : "";

    if (!infoResp.ok || !yandexId) {
      return htmlPage(
        "Ошибка профиля Яндекс",
        "Не удалось получить идентификатор аккаунта Яндекс ID.",
        targetRedirect,
        502,
      );
    }

    const displayName =
      (typeof info?.real_name === "string" && info.real_name.trim()) ||
      (typeof info?.display_name === "string" && info.display_name.trim()) ||
      (typeof info?.login === "string" && info.login.trim()) ||
      `Райдер ${yandexId.slice(0, 6)}`;

    const yandexEmail =
      (typeof info?.default_email === "string" && info.default_email.trim()) ||
      `ya_${yandexId}@auth.velasso.app`;

    let userEmail: string | null = null;
    let userId: string | null = null;

    const { data: existingProfile } = await admin
      .from("profiles")
      .select("id")
      .eq("yandex_id", yandexId)
      .maybeSingle();

    if (existingProfile?.id) {
      const { data: existingUser } = await admin.auth.admin.getUserById(
        existingProfile.id,
      );
      if (existingUser?.user?.email) {
        userId = existingUser.user.id;
        userEmail = existingUser.user.email;
      }
    }

    if (!userEmail) {
      const { data: created, error: createErr } =
        await admin.auth.admin.createUser({
          email: yandexEmail,
          email_confirm: true,
          user_metadata: {
            display_name: displayName,
            yandex_id: yandexId,
            auth_provider: "yandex",
          },
        });
      if (!createErr && created?.user?.email) {
        userId = created.user.id;
        userEmail = created.user.email;
      } else {
        userEmail = yandexEmail;
      }
    }

    const { data: linkData, error: linkErr } =
      await admin.auth.admin.generateLink({
        type: "magiclink",
        email: userEmail,
      });

    const tokenHash = linkData?.properties?.hashed_token;
    const resolvedUserId = userId ?? linkData?.user?.id ?? null;

    if (linkErr || !tokenHash) {
      return htmlPage(
        "Ошибка создания сессии",
        "Не удалось выдать сессию Velasso. Попробуйте позже.",
        targetRedirect,
        500,
      );
    }

    if (resolvedUserId) {
      await admin
        .from("profiles")
        .update({ yandex_id: yandexId })
        .eq("id", resolvedUserId)
        .is("yandex_id", null);
    }

    const finalRedirect = appendQueryParams(targetRedirect, {
      velasso_token_hash: tokenHash,
      velasso_provider: "yandex",
    });
    return Response.redirect(finalRedirect, 302);
  }

  return json({ error: "Unsupported action" }, 400);
});
