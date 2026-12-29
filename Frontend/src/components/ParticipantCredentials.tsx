import { useState, type FormEvent } from "react";
import type { User } from "@supabase/supabase-js";
import { supabase } from "../lib/supabase";
import { participantAuthError, validateStrongPassword } from "../lib/participant";
import PasswordRequirements from "./PasswordRequirements";

type Address = "atual" | "novo";
type Props = { user: User; onChange: (value: User) => void };
const field = "mt-1 w-full rounded-xl border border-slate-200 px-4 py-3 font-normal";
const button = "rounded-xl border border-emerald-900 px-4 py-2 text-sm font-black text-emerald-900 disabled:opacity-50";
const label = "block text-sm font-bold text-slate-700";
const panel = "mt-5 space-y-4 rounded-2xl border border-slate-200 p-5 text-sm text-slate-700";

export default function ParticipantCredentials({ user, onChange }: Props) {
  const [address, setAddress] = useState("");
  const [password, setPassword] = useState("");
  const [confirmation, setConfirmation] = useState("");
  const [busy, setBusy] = useState(false);
  const [feedback, setFeedback] = useState<{ form: string; error?: boolean; text: string }>();
  // Indicador visual desta solicitação. Só o Auth decide quando a troca foi concluída.
  const progressKey = "elo-confirmacao-" + user.email_change_sent_at;
  const [confirmed, setConfirmed] = useState(() => user.new_email ? sessionStorage.getItem(progressKey) : null);

  function submit(form: string, action: (element: HTMLFormElement) => Promise<void>) {
    return async (event: FormEvent<HTMLFormElement>) => {
      event.preventDefault();
      if (busy || !supabase) return;
      setBusy(true);
      setFeedback(undefined);
      try {
        await action(event.currentTarget);
      } catch {
        setFeedback({ form, error: true, text: "Não foi possível concluir. Atualize a página e tente novamente." });
      } finally {
        setBusy(false);
      }
    };
  }

  function message(form: string) {
    if (feedback?.form !== form) return null;
    return feedback.error
      ? <p role="alert" className="text-red-700">{feedback.text}</p>
      : <p role="status" className="text-emerald-900">{feedback.text}</p>;
  }

  async function requestChange(email: string) {
    if (!supabase) return;
    const fail = (text: string) => setFeedback({ form: "email", error: true, text });
    if (email === user.email) return fail("Informe um e-mail diferente do atual.");
    const { data, error } = await supabase.auth.updateUser({ email });
    if (error) return fail(participantAuthError(error, "Não foi possível solicitar a troca. Confira o endereço e tente novamente."));
    if (!data.user?.new_email) return fail("Não foi possível iniciar a confirmação. Atualize o perfil e confira o e-mail de acesso.");
    sessionStorage.removeItem(progressKey);
    setConfirmed(null);
    setAddress("");
    onChange(data.user);
    setFeedback({ form: "email", text: "Confira as duas caixas de entrada e as pastas de spam." });
  }

  function verification(which: Address, email: string) {
    if (confirmed === which) return <p role="status">E-mail {which} confirmado.</p>;
    return <form key={which + progressKey} className="space-y-2" onSubmit={submit("email", async (input) => {
        const token = String(new FormData(input).get("code") || "").trim();
        if (!supabase) return;
        const { error } = await supabase.auth.verifyOtp({ email, token, type: "email_change" });
        if (error) return setFeedback({ form: "email", error: true, text: participantAuthError(error, "Confira o código deste endereço ou solicite novos códigos.") });
        input.reset();
        const { data, error: reloadError } = await supabase.auth.getUser();
        if (reloadError || !data.user || data.user.id !== user.id) throw new Error();
        onChange(data.user);
        if (data.user.email === user.new_email && !data.user.new_email) {
          sessionStorage.removeItem(progressKey);
          setConfirmed(null);
          setFeedback({ form: "email", text: "E-mail atualizado. Use o novo endereço no próximo acesso." });
        } else if (data.user.email_change_sent_at === user.email_change_sent_at) {
          setConfirmed(which);
          sessionStorage.setItem(progressKey, which);
        }
    })}>
      <label className={label}>Código do e-mail {which} <span className="break-all font-normal">({email})</span>
        <input className={field} name="code" inputMode="numeric" autoComplete="one-time-code" required pattern="[0-9]{6}" maxLength={6} />
      </label>
      <button className={button} disabled={busy}>Confirmar e-mail {which}</button>
    </form>;
  }

  const savePassword = submit("senha", async () => {
    if (!supabase) return;
    const fail = (text: string) => setFeedback({ form: "senha", error: true, text });
    const invalid = validateStrongPassword(password);
    if (invalid) return fail(invalid);
    if (password !== confirmation) return fail("As senhas informadas não são iguais.");
    const { error } = await supabase.auth.updateUser({ password });
    if (error) return fail(participantAuthError(error, "Não foi possível trocar a senha. Entre novamente e tente outra vez."));
    setPassword("");
    setConfirmation("");
    setFeedback({ form: "senha", text: "Senha atualizada com sucesso." });
  });

  return <>
    <section className={panel}>
      <h2 className="font-black uppercase tracking-wider text-emerald-900">E-mail de acesso</h2>
      <p className="break-words">Seu e-mail atual é <strong>{user.email}</strong>. A troca mantém os contatos comerciais da empresa.</p>
      {user.new_email && user.email && <div className="space-y-4 rounded-xl bg-slate-50 p-4">
        <p className="break-words"><strong>Troca pendente para {user.new_email}.</strong> O endereço atual continua válido até a confirmação dos dois códigos.</p>
        {verification("atual", user.email)}
        {verification("novo", user.new_email)}
        <form onSubmit={submit("email", () => requestChange(user.new_email!))}><button disabled={busy} className={button}>Reenviar códigos</button></form>
      </div>}
      <form className="space-y-3" onSubmit={submit("email", () => requestChange(address.trim().toLowerCase()))}>
        <label className={label}>{user.new_email ? "Usar outro endereço" : "Novo e-mail de acesso"}
          <input className={field} type="email" required autoComplete="email" value={address} onChange={e => setAddress(e.target.value)} />
        </label>
        <button className={button} disabled={busy}>Solicitar troca de e-mail</button>
      </form>
      {message("email")}
    </section>
    <form className={panel} onSubmit={savePassword}>
      <h2 className="font-black uppercase tracking-wider text-emerald-900">Trocar senha</h2>
      <label className={label}>Nova senha<input className={field} required type="password" autoComplete="new-password" value={password} onChange={e => setPassword(e.target.value)} /></label>
      <PasswordRequirements password={password} />
      <label className={label}>Confirme a nova senha<input className={field} required type="password" autoComplete="new-password" value={confirmation} onChange={e => setConfirmation(e.target.value)} /></label>
      <button className={button} disabled={busy}>Salvar nova senha</button>
      {message("senha")}
    </form>
  </>;
}
