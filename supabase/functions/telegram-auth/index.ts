import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";

const corsHeaders: Record<string, string> = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
};

const WEB_APP_URL = "https://tekkerr.github.io/velasso/";
let webhookSyncedForToken = "";

function json(data: unknown, status = 200): Response {
  return new Response(JSON.stringify(data), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

function randomStateToken(): string {
  const bytes = new Uint8Array(24);
  crypto.getRandomValues(bytes);
  return btoa(String.fromCharCode(...bytes))
    .replace(/\+/g, "-")
    .replace(/\//g, "_")
    .replace(/=+$/g, "");
}

async function deriveWebhookSecret(botToken: string): Promise<string> {
  const input = new TextEncoder().encode(`velasso-tg-webhook:${botToken}`);
  const digest = await crypto.subtle.digest("SHA-256", input);
  const hex = Array.from(new Uint8Array(digest))
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
  return hex.slice(0, 48);
}

function timingSafeEquals(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) {
    diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  }
  return diff === 0;
}

async function ensureTelegramWebhook(
  botToken: string,
  supabaseUrl: string,
): Promise<void> {
  if (webhookSyncedForToken === botToken) return;
  const secretToken = await deriveWebhookSecret(botToken);
  const webhookUrl = `${supabaseUrl}/functions/v1/telegram-auth?action=webhook`;
  const resp = await fetch(
    `https://api.telegram.org/bot${botToken}/setWebhook`,
    {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        url: webhookUrl,
        secret_token: secretToken,
        allowed_updates: ["message"],
      }),
    },
  );
  const body = await resp.json();
  if (!resp.ok || !body?.ok) {
    throw new Error(
      `Telegram setWebhook failed: ${body?.description ?? resp.status}`,
    );
  }
  webhookSyncedForToken = botToken;
}

async function sendTelegramMessage(
  botToken: string,
  chatId: number,
  text: string,
  buttonLabel?: string,
  buttonUrl?: string,
): Promise<void> {
  const payload: Record<string, unknown> = {
    chat_id: chatId,
    text,
  };
  if (buttonLabel && buttonUrl) {
    payload.reply_markup = {
      inline_keyboard: [[{ text: buttonLabel, url: buttonUrl }]],
    };
  }
  await fetch(`https://api.telegram.org/bot${botToken}/sendMessage`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(payload),
  });
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  const url = new URL(req.url);
  const action = url.searchParams.get("action") ?? "status";

  const supabaseUrl = Deno.env.get("SUPABASE_URL") ?? "";
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
  const botToken = Deno.env.get("TELEGRAM_BOT_TOKEN")?.trim() ?? "";
  const botUsername =
    Deno.env.get("TELEGRAM_BOT_USERNAME")?.trim().replace(/^@/, "") ?? "";
  const isConfigured = botToken.length > 0 && botUsername.length > 0;

  if (action === "status") {
    return json({
      configured: isConfigured,
      bot_username: isConfigured ? botUsername : null,
    });
  }

  if (!supabaseUrl || !serviceRoleKey) {
    return json({ error: "Supabase service environment missing" }, 500);
  }

  const admin = createClient(supabaseUrl, serviceRoleKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

  if (action === "init" && req.method === "POST") {
    if (!isConfigured) {
      return json(
        {
          error: "telegram_not_configured",
          message:
            "Telegram-бот пока не настроен: добавьте секреты TELEGRAM_BOT_TOKEN и TELEGRAM_BOT_USERNAME в Supabase.",
        },
        503,
      );
    }

    try {
      await ensureTelegramWebhook(botToken, supabaseUrl);

      const state = randomStateToken();
      await admin
        .from("auth_sessions")
        .delete()
        .lt("expires_at", new Date().toISOString());

      const { error: insertErr } = await admin.from("auth_sessions").insert({
        provider: "telegram",
        state_token: state,
        status: "pending",
      });
      if (insertErr) {
        throw insertErr;
      }

      return json({
        state,
        bot_url: `https://t.me/${botUsername}?start=login_${state}`,
        deep_link: `tg://resolve?domain=${botUsername}&start=login_${state}`,
        expires_in: 600,
      });
    } catch (err) {
      return json(
        {
          error: "telegram_init_failed",
          message: err instanceof Error ? err.message : String(err),
        },
        500,
      );
    }
  }

  if (action === "webhook" && req.method === "POST") {
    if (!isConfigured) {
      return json({ ok: true });
    }

    const expectedSecret = await deriveWebhookSecret(botToken);
    const receivedSecret =
      req.headers.get("x-telegram-bot-api-secret-token")?.trim() ?? "";
    if (!timingSafeEquals(receivedSecret, expectedSecret)) {
      return json({ error: "Unauthorized webhook secret" }, 401);
    }

    const update = await req.json().catch(() => null);
    const msg = update?.message;
    const text: string = typeof msg?.text === "string" ? msg.text.trim() : "";
    const from = msg?.from;
    const chatId: number | undefined = msg?.chat?.id;

    if (!chatId || !from?.id) {
      return json({ ok: true });
    }

    if (!text.startsWith("/start login_")) {
      await sendTelegramMessage(
        botToken,
        chatId,
        "Привет! Это бот входа Velasso.\nНажмите «Войти через Telegram» на сайте или в приложении, чтобы привязать аккаунт.",
        "Открыть Velasso",
        WEB_APP_URL,
      );
      return json({ ok: true });
    }

    const state = text.slice("/start login_".length).trim();
    if (!state) {
      return json({ ok: true });
    }

    const { data: sessionRow } = await admin
      .from("auth_sessions")
      .select("id, status, expires_at")
      .eq("provider", "telegram")
      .eq("state_token", state)
      .maybeSingle();

    if (
      !sessionRow ||
      sessionRow.status !== "pending" ||
      new Date(sessionRow.expires_at).getTime() <= Date.now()
    ) {
      await sendTelegramMessage(
        botToken,
        chatId,
        "Ссылка для входа устарела. Вернитесь в Velasso и нажмите «Войти через Telegram» ещё раз.",
        "Открыть Velasso",
        WEB_APP_URL,
      );
      return json({ ok: true });
    }

    const telegramId = Number(from.id);
    const telegramUsername =
      typeof from.username === "string" ? from.username : null;
    const displayName = [from.first_name, from.last_name]
      .filter((s) => typeof s === "string" && s.trim().length > 0)
      .join(" ")
      .trim() || (telegramUsername ? `@${telegramUsername}` : `Райдер ${telegramId}`);

    // Anti-multiaccount lookup: reuse existing profile linked to this Telegram ID
    let userEmail: string | null = null;
    let userId: string | null = null;

    const { data: existingProfile } = await admin
      .from("profiles")
      .select("id")
      .eq("telegram_id", telegramId)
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
      const syntheticEmail = `tg_${telegramId}@auth.velasso.app`;
      const { data: created, error: createErr } =
        await admin.auth.admin.createUser({
          email: syntheticEmail,
          email_confirm: true,
          user_metadata: {
            display_name: displayName,
            telegram_id: telegramId,
            telegram_username: telegramUsername,
            auth_provider: "telegram",
          },
        });

      if (!createErr && created?.user?.email) {
        userId = created.user.id;
        userEmail = created.user.email;
      } else {
        userEmail = syntheticEmail;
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
      await sendTelegramMessage(
        botToken,
        chatId,
        "Не удалось завершить вход. Попробуйте ещё раз через минуту.",
      );
      return json({ ok: true });
    }

    if (resolvedUserId) {
      await admin
        .from("profiles")
        .update({
          telegram_id: telegramId,
          telegram_username: telegramUsername,
        })
        .eq("id", resolvedUserId);
    }

    await admin
      .from("auth_sessions")
      .update({
        status: "completed",
        token_hash: tokenHash,
        auth_email: userEmail,
        telegram_id: telegramId,
        display_name: displayName,
      })
      .eq("id", sessionRow.id)
      .eq("status", "pending");

    await sendTelegramMessage(
      botToken,
      chatId,
      `Готово, ${displayName}! Вход в Velasso подтверждён, возвращайтесь во вкладку браузера или нажмите кнопку ниже.`,
      "Открыть Velasso",
      `${WEB_APP_URL}?tg_state=${encodeURIComponent(state)}`,
    );

    return json({ ok: true });
  }

  if (action === "poll" && req.method === "POST") {
    const body = await req.json().catch(() => ({}));
    const state = typeof body?.state === "string" ? body.state.trim() : "";
    if (!state) {
      return json({ status: "expired" });
    }

    const { data: row } = await admin
      .from("auth_sessions")
      .select("id, status, token_hash, auth_email, expires_at")
      .eq("provider", "telegram")
      .eq("state_token", state)
      .maybeSingle();

    if (!row || new Date(row.expires_at).getTime() <= Date.now()) {
      return json({ status: "expired" });
    }

    if (row.status === "completed" && row.token_hash) {
      // Consume one-time token atomically so it cannot be replayed
      const { data: consumed } = await admin
        .from("auth_sessions")
        .update({ status: "expired", token_hash: null })
        .eq("id", row.id)
        .eq("status", "completed")
        .select("id")
        .maybeSingle();

      if (!consumed) {
        return json({ status: "expired" });
      }

      return json({
        status: "completed",
        token_hash: row.token_hash,
        email: row.auth_email,
      });
    }

    if (row.status === "pending") {
      return json({ status: "pending" });
    }

    return json({ status: "expired" });
  }

  return json({ error: "Unsupported action or method" }, 400);
});
