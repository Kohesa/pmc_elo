import { useState, type FormEvent } from "react";
import { Loader2, LockKeyhole } from "lucide-react";
import { Link } from "react-router-dom";
import ParticipantShell from "../components/ParticipantShell";
import { supabase } from "../lib/supabase";
import { participantAuthError } from "../lib/participant";

type LoginProps = {
  access: "signedOut" | "denied" | "error";
  onRetry: () => void;
};

export default function Login({ access, onRetry }: LoginProps) {
  const [email, setEmail] = useState("");
  const [password, setPassword] = useState("");
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState("");

  const submit = async (event: FormEvent) => {
    event.preventDefault();
    if (!supabase || loading) return;
    setLoading(true);
    setError("");
    const fallback = "Não foi possível entrar agora. Tente novamente em instantes.";
    try {
      // A rota reage à nova sessão e só libera o painel após verificar a permissão.
      const { error: loginError } = await supabase.auth.signInWithPassword({ email: email.trim(), password });
      if (loginError) setError(participantAuthError(loginError, fallback));
    } catch {
      setError(fallback);
    } finally {
      setLoading(false);
    }
  };

  return (
    <ParticipantShell
      eyebrow="Operação interna"
      title="Acesso administrativo"
      subtitle="Entre para gerenciar os documentos da IA e consultar os cadastros da Elo."
    >
      {access === "denied" && (
        <div className="mb-5 text-sm text-slate-700" role="status">
          <p>Esta conta não tem acesso à administração. Entre com uma conta de administrador ou volte ao seu cadastro.</p>
          <Link className="mt-2 inline-block font-bold text-blue-800 underline" to="/meu-cadastro">Voltar ao meu cadastro</Link>
        </div>
      )}
      {access === "error" && (
        <div className="mb-5 text-sm text-red-700" role="alert">
          <p>Não foi possível verificar seu acesso à administração.</p>
          {supabase && <button type="button" className="mt-2 font-bold underline" onClick={onRetry}>Tentar novamente</button>}
        </div>
      )}
      <form onSubmit={submit} className="admin-login-form">
        <div className="admin-login-form__icon" aria-hidden="true"><LockKeyhole size={23} /></div>
        <div className="admin-login-form__fields">
          <label>E-mail<input type="email" autoComplete="email" required value={email} onChange={(event) => setEmail(event.target.value)} /></label>
          <label>Senha<input type="password" autoComplete="current-password" required value={password} onChange={(event) => setPassword(event.target.value)} /></label>
        </div>
        {error && <p className="admin-login-form__error" role="alert">{error}</p>}
        <button disabled={loading || !supabase} className="admin-login-form__submit">{loading && <Loader2 className="animate-spin" size={18} />} Entrar</button>
      </form>
    </ParticipantShell>
  );
}
