import { useEffect, useId, useState, type FormEvent } from "react";
import { Eye, EyeOff, Loader2 } from "lucide-react";
import { Link, useLocation, useNavigate, useSearchParams } from "react-router-dom";
import ParticipantShell from "../components/ParticipantShell";
import PasswordRequirements from "../components/PasswordRequirements";
import { PASSWORD_MIN_LENGTH, RESEND_SECONDS, participantAuthError, validateStrongPassword } from "../lib/participant";
import { createRecoveryAuth, supabase } from "../lib/supabase";

export default function ParticipantLogin({ recovery = false }: { recovery?: boolean }) {
  const { state } = useLocation();
  const [recoveryAuth] = useState(() => recovery ? createRecoveryAuth() : null);
  const auth = recovery ? recoveryAuth : supabase?.auth;
  const navigate = useNavigate();
  const [params] = useSearchParams();
  const [step, setStep] = useState<"login" | "email" | "code" | "password" | "redirect">(
    recovery || params.has("primeiro-acesso") ? "email" : "login",
  );
  const [email, setEmail] = useState("");
  const [otp, setOtp] = useState("");
  const [password, setPassword] = useState("");
  const [passwordConfirmation, setPasswordConfirmation] = useState("");
  const [resendUntil, setResendUntil] = useState(0);
  const [resendSeconds, setResendSeconds] = useState(0);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState("");
  const isFinishing = step === "password" || step === "redirect";

  useEffect(() => {
    if (step !== "code" || !resendUntil) return;
    const tick = () => setResendSeconds(Math.max(0, Math.ceil((resendUntil - Date.now()) / 1000)));
    tick();
    const timer = window.setInterval(tick, 1000);
    return () => window.clearInterval(timer);
  }, [resendUntil, step]);

  const changeStep = (next: "login" | "email") => {
    setError("");
    setOtp("");
    setPassword("");
    setPasswordConfirmation("");
    setStep(next);
  };

  const submit = async (action: () => Promise<void>) => {
    if (loading) return;
    setLoading(true);
    setError("");
    try {
      await action();
    } catch {
      setError("Não foi possível concluir esta etapa. Tente novamente.");
    } finally {
      setLoading(false);
    }
  };

  const sendOtp = () => submit(async () => {
    if (!auth) return setError("O serviço de acesso está indisponível no momento.");
    const normalizedEmail = email.trim().toLowerCase();
    const { error: requestError } = recovery
      ? await auth.resetPasswordForEmail(normalizedEmail)
      : await auth.signInWithOtp({ email: normalizedEmail, options: { shouldCreateUser: true } });
    if (requestError && !(recovery && requestError.code === "user_not_found")) {
      return setError(participantAuthError(requestError, "Não foi possível enviar o código agora. Tente novamente em instantes."));
    }
    setEmail(normalizedEmail);
    setOtp("");
    setResendSeconds(RESEND_SECONDS);
    setResendUntil(Date.now() + RESEND_SECONDS * 1000);
    setStep("code");
  });

  const updateOtp = (value: string) => {
    setOtp(value.replace(/\D/g, ""));
    setError("");
  };

  const verifyOtp = (event: FormEvent) => {
    event.preventDefault();
    void submit(async () => {
      if (!auth) return setError("O serviço de acesso está indisponível no momento.");
      if (!/^\d{6,10}$/.test(otp)) return setError("Digite o código completo que você recebeu por e-mail.");
      const { data, error: verifyError } = await auth.verifyOtp({ email, token: otp, type: recovery ? "recovery" : "email" });
      if (verifyError || !data.session) {
        return setError(participantAuthError(verifyError ?? {}, "Não foi possível confirmar o código. Confira os dígitos ou solicite outro."));
      }
      setOtp("");
      setStep("password");
    });
  };

  const redirectAfterFirstAccess = async () => {
    if (!supabase) return setError("O serviço de acesso está indisponível no momento.");
    const { data, error: resolutionError } = await supabase.rpc("rpc_resolver_primeiro_acesso");
    if (resolutionError?.code === "42501") {
      await supabase.auth.signOut({ scope: "local" });
      changeStep("email");
      return setError("Confirme um novo código por e-mail para continuar.");
    }
    if (resolutionError?.code === "23505") {
      await supabase.auth.signOut({ scope: "local" });
      changeStep("email");
      return setError("Não foi possível vincular seu cadastro automaticamente. Entre em contato com o suporte da Elo.");
    }
    if (resolutionError || !["empresa_existente", "cadastro_existente_sem_empresa", "novo_cadastro"].includes(data)) {
      return setError("Não foi possível localizar seu cadastro agora. Tente continuar novamente.");
    }
    navigate(data === "empresa_existente" ? "/meu-cadastro" : "/cadastro", { replace: true });
  };

  const definePassword = (event: FormEvent) => {
    event.preventDefault();
    const passwordError = validateStrongPassword(password);
    if (passwordError) return setError(passwordError);
    if (password !== passwordConfirmation) return setError("As senhas informadas não são iguais.");
    void submit(async () => {
      if (!auth) return setError("O serviço de acesso está indisponível no momento.");
      const { data: { user }, error: sessionError } = await auth.getUser();
      if (sessionError || user?.email?.toLowerCase() !== email) {
        changeStep("email");
        return setError("Confirme um novo código por e-mail para continuar.");
      }
      const { error: updateError } = await auth.updateUser({ password });
      if (updateError) return setError(participantAuthError(updateError, "Não foi possível definir a senha. Tente novamente."));
      setPassword("");
      setPasswordConfirmation("");
      if (recovery) {
        await auth.signOut({ scope: "local" });
        navigate("/entrar", { replace: true, state: { passwordReset: true } });
        return;
      }
      setStep("redirect");
      await redirectAfterFirstAccess();
    });
  };

  const signInEmail = (event: FormEvent) => {
    event.preventDefault();
    void submit(async () => {
      if (!supabase) return setError("O serviço de acesso está indisponível no momento.");
      const { error: signInError } = await supabase.auth.signInWithPassword({ email: email.trim(), password });
      if (signInError) return setError(participantAuthError(signInError, "E-mail ou senha inválidos."));
      navigate("/meu-cadastro", { replace: true });
    });
  };

  return (
    <ParticipantShell
      title={recovery ? "Redefinir minha senha" : "Entrar no meu cadastro"}
      subtitle={recovery ? "Use seu e-mail de acesso para criar uma nova senha." : "Acesse ou cadastre sua empresa com seu e-mail de acesso à Elo."}
    >
      {step === "login" && state?.passwordReset && <p role="status" className="mb-4 rounded-xl bg-emerald-50 p-4 text-sm">Senha redefinida. Entre com sua nova senha.</p>}
      {!recovery && !isFinishing && <div className="mb-6 grid grid-cols-2 rounded-xl bg-slate-100 p-1">
        <button type="button" disabled={loading} aria-pressed={step === "login"} onClick={() => changeStep("login")} className={`rounded-lg px-3 py-2 text-sm font-black ${step === "login" ? "bg-white text-emerald-900 shadow" : "text-slate-500"}`}>E-mail e senha</button>
        <button type="button" disabled={loading} aria-pressed={step !== "login"} onClick={() => { if (step === "login") changeStep("email"); }} className={`rounded-lg px-3 py-2 text-sm font-black ${step !== "login" ? "bg-white text-emerald-900 shadow" : "text-slate-500"}`}>Primeiro acesso</button>
      </div>}
      {step === "login" && <form onSubmit={signInEmail} className="space-y-4">
        <Field label="E-mail" type="email" autoComplete="email" value={email} onChange={setEmail} />
        <Field label="Senha" type="password" autoComplete="current-password" value={password} onChange={setPassword} />
        <Link className="inline-block text-sm font-bold text-emerald-800" to="/esqueci-senha">Esqueci minha senha</Link>
        <Submit loading={loading}>Entrar</Submit>
      </form>}
      {step === "email" && <form onSubmit={(event) => { event.preventDefault(); void sendOtp(); }} className="space-y-4">
        {!recovery && <p className="rounded-xl bg-emerald-50 p-4 text-sm leading-6 text-emerald-950">Confirme seu e-mail para acessar uma empresa já cadastrada ou começar um novo cadastro.</p>}
        <Field label="E-mail de acesso" type="email" autoComplete="email" value={email} onChange={setEmail} />
        <Submit loading={loading}>Enviar código</Submit>
      </form>}
      {step === "code" && <form onSubmit={verifyOtp} className="space-y-4">
        <p role="status" className="text-sm text-slate-600">{recovery ? "Se houver uma conta com este e-mail, você receberá um código para redefinir a senha." : "Confira seu e-mail para obter o código de acesso."} Verifique também a pasta de spam.</p>
        <div>
          <div className="flex flex-wrap items-baseline justify-between gap-2">
            <label htmlFor="email-otp" className="text-sm font-bold text-slate-700">Código recebido por e-mail</label>
            <span id="otp-count" className="text-xs tabular-nums text-slate-500">
              {otp.length} {otp.length === 1 ? "dígito" : "dígitos"}
            </span>
          </div>
          <input id="email-otp" required type="text" inputMode="numeric" autoComplete="one-time-code"
            aria-describedby="otp-count" placeholder="Digite ou cole o código completo"
            className="mt-1.5 w-full rounded-xl border border-slate-200 px-4 py-3 tabular-nums outline-none focus:border-emerald-700"
            value={otp} onChange={(event) => updateOtp(event.target.value)}
            onPaste={(event) => {
              const pasted = event.clipboardData.getData("text").replace(/[\s-]/g, "");
              if (/^\d{6,10}$/.test(pasted)) {
                event.preventDefault();
                updateOtp(pasted);
              }
            }}
          />
        </div>
        <Submit loading={loading}>Confirmar código</Submit>
        <div className="flex flex-wrap justify-between gap-3 text-sm font-bold text-emerald-800">
          <button type="button" disabled={loading || resendSeconds > 0} onClick={() => void sendOtp()} className="disabled:text-slate-500">{resendSeconds > 0 ? `Reenviar em ${resendSeconds}s` : "Reenviar código"}</button>
          <button type="button" disabled={loading} onClick={() => changeStep("email")}>Trocar e-mail</button>
        </div>
      </form>}
      {step === "password" && <form onSubmit={definePassword} className="space-y-4">
        <p role="status" className="text-sm text-slate-600">E-mail confirmado. Defina a senha que você usará para entrar na Elo.</p>
        <Field label="Crie uma senha forte" type="password" value={password} onChange={setPassword} minLength={PASSWORD_MIN_LENGTH} autoComplete="new-password" />
        <PasswordRequirements password={password} />
        <Field label="Confirme a senha" type="password" confirmation value={passwordConfirmation} onChange={setPasswordConfirmation} minLength={PASSWORD_MIN_LENGTH} autoComplete="new-password" />
        <Submit loading={loading}>{recovery ? "Redefinir senha" : "Salvar senha e continuar"}</Submit>
      </form>}
      {step === "redirect" && <form onSubmit={(event) => { event.preventDefault(); void submit(redirectAfterFirstAccess); }}>
        <Submit loading={loading}>Continuar para meu cadastro</Submit>
      </form>}
      {recovery && !loading && <Link to="/entrar" className="mt-5 block text-center text-sm font-bold text-emerald-800">Voltar para entrar</Link>}
      {error && <p role="alert" className="mt-4 rounded-xl bg-red-50 p-3 text-sm font-semibold text-red-700">{error}</p>}
      {step === "login" && <p className="mt-7 text-center text-sm text-slate-600">Ainda não possui cadastro? <Link to="/cadastro" className="font-black text-emerald-800">Criar pela web</Link></p>}
    </ParticipantShell>
  );
}

type FieldProps = {
  label: string;
  value: string;
  onChange: (value: string) => void;
  type: "email" | "password";
  autoComplete: string;
  minLength?: number;
  confirmation?: boolean;
};

function Field({ label, value, onChange, type, autoComplete, minLength, confirmation }: FieldProps) {
  const id = useId();
  const [visible, setVisible] = useState(false);
  const isPassword = type === "password";
  const action = `${visible ? "Ocultar" : "Mostrar"} ${confirmation ? "confirmação de senha" : "senha"}`;
  const Icon = visible ? EyeOff : Eye;

  return (
    <div className="text-sm font-bold text-slate-700">
      <label className="block" htmlFor={id}>{label}</label>
      <div className="relative mt-1.5">
        <input
          id={id}
          required
          type={isPassword && visible ? "text" : type}
          autoComplete={autoComplete}
          minLength={minLength}
          value={value}
          onChange={(event) => onChange(event.target.value)}
          className={`w-full rounded-xl border border-slate-200 py-3 pl-4 font-normal outline-none focus:border-emerald-700 ${isPassword ? "pr-12 [&::-ms-reveal]:hidden" : "pr-4"}`}
        />
        {isPassword && (
          <button
            type="button"
            aria-label={action}
            aria-controls={id}
            title={action}
            onClick={() => setVisible((current) => !current)}
            className="absolute inset-y-0 right-0 flex w-11 items-center justify-center rounded-xl text-slate-500 hover:text-blue-800 focus-visible:text-blue-800"
          >
            <Icon size={19} aria-hidden="true" />
          </button>
        )}
      </div>
    </div>
  );
}

function Submit({ loading, children }: { loading: boolean; children: string }) {
  return <button type="submit" disabled={loading} className="flex w-full items-center justify-center gap-2 rounded-xl bg-emerald-900 px-4 py-3 font-black text-white disabled:opacity-60">{loading && <Loader2 className="animate-spin" size={18} />}{children}</button>;
}
