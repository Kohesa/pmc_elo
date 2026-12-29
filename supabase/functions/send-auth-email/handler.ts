import { Webhook } from "npm:standardwebhooks@1.0.0";

type Env = (name: string) => string | undefined;
type Http = (url: string, init: RequestInit) => Promise<Response>;
class TemplateError extends Error {
  constructor(reason: "evento_incompleto" | "destinatario_ausente" | "acao_desconhecida" | "codigo_invalido" | "troca_incompleta") {
    super(reason);
  }
}
type Payload = {
  user: { email: string; new_email?: string };
  email_data: { email_action_type: string; token: string; token_new?: string; token_hash?: string };
};

const templates = new Map([
  ["signup", ["Confirme seu e-mail", "Digite este código na tela de cadastro ou de primeiro acesso."]],
  ["magiclink", ["Confirme seu acesso", "Digite este código na tela de primeiro acesso."]],
  ["recovery", ["Redefina sua senha", "Digite este código em Esqueci minha senha para criar uma nova senha."]],
  ["email_change", ["Confirme a troca de e-mail", "Em Meu cadastro, digite este código no campo correspondente a este endereço."]],
  ["reauthentication", ["Confirme sua identidade", "Use este código para confirmar a alteração solicitada."]],
]);

function escapeHtml(value: string) {
  return value.replaceAll("&", "&amp;").replaceAll("<", "&lt;").replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;").replaceAll("'", "&#39;");
}

function messages({ user, email_data: data }: Payload, env: Env) {
  if (!user || !data) throw new TemplateError("evento_incompleto");
  const brand = env("AUTH_EMAIL_BRAND_NAME")?.trim() || "Elo Connect";
  const support = env("AUTH_EMAIL_SUPPORT_EMAIL")?.trim();
  function mail(to: string, title: string, instruction: string, action: string) {
    if (!to) throw new TemplateError("destinatario_ausente");
    const content = `<!doctype html><html lang="pt-BR"><body style="background:#eef3ff;font:16px/1.6 Arial,sans-serif;color:#102143;padding:20px">
      <div style="max-width:510px;margin:auto;background:white;border-radius:16px;padding:28px">
      <strong style="color:#2046b0">${escapeHtml(brand)}</strong>
      <h2>${title}</h2><p>${instruction}</p>
      <p style="padding:16px;text-align:center;background:#eff4ff;font-size:26px;color:#183988;font-weight:bold">${action}</p>
      <p>Não compartilhe esta mensagem. Se você não fez essa solicitação, ignore o e-mail.</p>
      ${support ? "<p>Precisa de ajuda? " + escapeHtml(support) + "</p>" : ""}
      </div></body></html>`;
    return { to, subject: title + " | " + brand, body: { contentType: "HTML", content } };
  }
  if (data.email_action_type === "invite" && data.token_hash) {
    const link = new URL("/auth/v1/verify", env("SUPABASE_URL"));
    link.searchParams.set("type", "invite");
    link.searchParams.set("token", data.token_hash);
    return [mail(user.email, "Convite de acesso", "Use o botão para aceitar o convite.",
      `<a href="${escapeHtml(link.href)}">Aceitar convite</a>`)];
  }
  const template = templates.get(data.email_action_type);
  if (!template) throw new TemplateError("acao_desconhecida");
  function code(to: string, token: string) {
    if (typeof token !== "string" || !/^\d{6,10}$/.test(token)) throw new TemplateError("codigo_invalido");
    return mail(to, template![0], template![1], token);
  }
  if (data.email_action_type === "email_change") {
    // A Elo exige a confirmação das duas caixas. Nunca encaminhar um código à outra.
    if (!user.new_email || !data.token_new || user.email === user.new_email) throw new TemplateError("troca_incompleta");
    return [code(user.email, data.token), code(user.new_email, data.token_new)];
  }
  return [code(user.email, data.token)];
}

function failure(status: number) {
  return Response.json({ error: { http_code: status, message: "Não foi possível enviar o e-mail de acesso." } }, { status });
}

export async function handle(request: Request, env: Env, http: Http): Promise<Response> {
  if (request.method !== "POST") return failure(405);
  const secret = env("SEND_EMAIL_HOOK_SECRET")?.trim().replace(/^v1,whsec_/, "");
  if (!secret) return failure(500);
  let payload: Payload;
  try {
    payload = new Webhook(secret).verify(await request.text(), Object.fromEntries(request.headers)) as Payload;
  } catch {
    return failure(401);
  }

  let stage = "configuracao";
  try {
    const required = (key: string) => {
      const value = env(key)?.trim();
      if (!value) throw new Error(key);
      return value;
    };
    if (!["microsoft", "graph", "outlook"].includes((env("EMAIL_PROVIDER") || "microsoft").toLowerCase())) {
      return failure(500);
    }
    const sender = required("MS_SENDER_EMAIL");
    const replyTo = env("AUTH_EMAIL_REPLY_TO")?.trim();
    const tenant = encodeURIComponent(required("MS_TENANT_ID"));
    const credentials = new URLSearchParams({
      client_id: required("MS_CLIENT_ID"), client_secret: required("MS_CLIENT_SECRET"),
      grant_type: "client_credentials", scope: "https://graph.microsoft.com/.default",
    });
    stage = "modelo";
    const mails = messages(payload, env);
    // O limite do HTTP hook vale para o conjunto de requisições.
    const signal = AbortSignal.timeout(4200);
    stage = "autenticacao";
    const token = await http(`https://login.microsoftonline.com/${tenant}/oauth2/v2.0/token`,
      { method: "POST", body: credentials, signal });
    if (!token.ok) throw new Error(String(token.status));
    const { access_token } = await token.json();
    if (!access_token) throw new Error("token");
    stage = "envio";
    await Promise.all(mails.map(async ({ to, subject, body }) => {
      const sent = await http(`https://graph.microsoft.com/v1.0/users/${encodeURIComponent(sender)}/sendMail`, {
        method: "POST", signal,
        headers: { Authorization: "Bearer " + access_token, "Content-Type": "application/json" },
        body: JSON.stringify({
          message: {
            subject, body, toRecipients: [{ emailAddress: { address: to } }],
            ...(replyTo && { replyTo: [{ emailAddress: { address: replyTo } }] }),
          },
          saveToSentItems: true,
        }),
      });
      if (sent.status !== 202) throw new Error(String(sent.status));
    }));
    console.info("send-auth-email", { stage: "aceito", count: mails.length });
    return Response.json({});
  } catch (error) {
    // Nunca registrar payload, tokens, destinatários ou o corpo de erros do Graph.
    const status = error instanceof Error && /^\d{3}$/.test(error.message) ? Number(error.message) : undefined;
    if (error instanceof TemplateError) {
      const data = payload?.email_data;
      console.error("send-auth-email", {
        stage, motivo: error.message,
        acao: data && templates.has(data.email_action_type) ? data.email_action_type : "outra",
        tamanho_codigo: typeof data?.token === "string" ? data.token.length : null,
      });
    } else {
      console.error("send-auth-email", { stage, status });
    }
    return failure(500);
  }
}
