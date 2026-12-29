import { Webhook } from "npm:standardwebhooks@1.0.0";
import { handle } from "../functions/send-auth-email/handler.ts";

const secret = btoa("chave-de-teste-exclusiva-local");
const vars: Record<string, string> = {
  SEND_EMAIL_HOOK_SECRET: "v1,whsec_" + secret,
  MS_TENANT_ID: "tenant",
  MS_CLIENT_ID: "app",
  MS_CLIENT_SECRET: "secret",
  MS_SENDER_EMAIL: "elo@example.com",
};

function check(ok: boolean) {
  if (!ok) throw new Error("Falha na verificação do hook");
}

async function run(action: string, options: { tamper?: boolean; status?: number; single?: boolean; token?: string } = {}) {
  const body = JSON.stringify({
    user: { email: "atual@example.com", new_email: "novo@example.com" },
    email_data: { email_action_type: action, token: options.token ?? "012345", token_new: options.single ? "" : "654321" },
  });
  const id = "msg_test";
  const now = new Date();
  const req = new Request("https://example.com", {
    method: "POST",
    body: options.tamper ? body + " " : body,
    headers: {
      "webhook-id": id, "webhook-timestamp": String(Math.floor(now.getTime() / 1000)),
      "webhook-signature": new Webhook(secret).sign(id, now, body),
    },
  });
  const messages = new Map<string, string>();
  let logins = 0;
  const response = await handle(req, (key) => vars[key], (url, init) => {
    if (url === "https://login.microsoftonline.com/tenant/oauth2/v2.0/token") {
      logins++;
      return Promise.resolve(Response.json({ access_token: "test" }));
    }
    check(url === "https://graph.microsoft.com/v1.0/users/elo%40example.com/sendMail");
    check(new Headers(init.headers).get("authorization") === "Bearer test");
    const { message } = JSON.parse(String(init.body));
    check(message.toRecipients.length === 1);
    messages.set(message.toRecipients[0].emailAddress.address, message.body.content);
    return Promise.resolve(new Response("detalhe interno", { status: options.status ?? 202 }));
  });
  return { response, messages, logins };
}

Deno.test("corpo adulterado não chega ao Graph", async () => {
  const r = await run("signup", { tamper: true });
  check(r.response.status === 401 && !r.logins && !r.messages.size);
});

Deno.test("primeiro acesso e recuperação usam o código original, inclusive zero inicial", async () => {
  for (const type of ["signup", "magiclink", "recovery", "reauthentication"]) {
    const r = await run(type);
    check(r.response.ok && r.messages.size === 1 && r.logins === 1);
    const html = r.messages.get("atual@example.com")!;
    check(html.includes("012345") && html.includes("Elo Connect") && !html.includes("654321"));
    check(html.includes("Redefina sua senha") === (type === "recovery"));
  }
});

Deno.test("recuperação envia o código inteiro de 6 a 10 dígitos e rejeita formatos inválidos antes do Graph", async () => {
  for (const token of ["012345", "0123456", "01234567", "012345678", "0123456789"]) {
    const r = await run("recovery", { token });
    check(r.response.ok && r.messages.get("atual@example.com")!.includes(">" + token + "</p>"));
  }
  for (const token of ["", "12345", "12345678901", "12345a"]) {
    const r = await run("recovery", { token });
    check(r.response.status === 500 && !r.logins && !r.messages.size);
  }
});

Deno.test("troca segura exige dois códigos e separa os destinatários", async () => {
  const r = await run("email_change");
  const current = r.messages.get("atual@example.com")!;
  const next = r.messages.get("novo@example.com")!;
  check(r.response.ok && r.logins === 1 && r.messages.size === 2);
  check(current.includes("012345") && !current.includes("654321"));
  check(next.includes("654321") && !next.includes("012345"));
  const missing = await run("email_change", { single: true });
  check(!missing.response.ok && !missing.logins);
});

Deno.test("falha do Graph não indica sucesso nem expõe corpo ou credenciais", async () => {
  const r = await run("recovery", { status: 403 });
  check(r.response.status === 500);
  check(!/detalhe interno|secret|012345|@example/.test(await r.response.text()));
});
