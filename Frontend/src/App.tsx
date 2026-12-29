import { useEffect, useState } from "react";
import { BrowserRouter, Navigate, Outlet, Route, Routes, useMatch } from "react-router-dom";
import AdminLayout from "./components/AdminLayout";
import EloChatLauncher from "./components/EloChatLauncher";
import AdminCadastros from "./pages/AdminCadastros";
import AdminKnowledgeBase from "./pages/AdminKnowledgeBase";
import Landing from "./pages/Landing";
import LegalPage from "./pages/LegalPage";
import Login from "./pages/Login";
import ParticipantLogin from "./pages/ParticipantLogin";
import ParticipantProfile from "./pages/ParticipantProfile";
import ParticipantRegister from "./pages/ParticipantRegister";
import { supabase } from "./lib/supabase";

type AdminAccess = "checking" | "signedOut" | "allowed" | "denied" | "error";

function ProtectedAdmin() {
  const isLogin = useMatch("/login");
  const [access, setAccess] = useState<AdminAccess>("checking");
  const [sessionKey, setSessionKey] = useState<string | null>(null);
  const [attempt, setAttempt] = useState(0);

  useEffect(() => {
    if (!supabase) {
      setAccess("error");
      return;
    }
    // INITIAL_SESSION também cobre quem já entrou pelo cadastro de participante.
    let previous: string | null | undefined;
    const { data: { subscription } } = supabase.auth.onAuthStateChange((_event, session) => {
      const key = session?.access_token ?? null;
      if (key === previous) return;
      previous = key;
      setAccess(key ? "checking" : "signedOut");
      setSessionKey(key);
    });
    return () => subscription.unsubscribe();
  }, []);

  useEffect(() => {
    const client = supabase;
    if (!client || !sessionKey) return;
    let active = true;
    const controller = new AbortController();
    const timeout = window.setTimeout(() => controller.abort(), 15000);
    async function checkPermission() {
      try {
        const { data, error } = await client.rpc("rpc_admin_kb_is_admin").abortSignal(controller.signal);
        if (active) setAccess(error ? "error" : data === true ? "allowed" : "denied");
      } catch {
        if (active) setAccess("error");
      } finally {
        window.clearTimeout(timeout);
      }
    }
    void checkPermission();
    return () => {
      active = false;
      window.clearTimeout(timeout);
      controller.abort();
    };
  }, [sessionKey, attempt]);

  if (access === "checking") return <div role="status" className="grid min-h-screen place-items-center text-sm font-semibold text-slate-600">Verificando acesso...</div>;
  if (access === "allowed") return <Outlet />;
  if (!isLogin) return <Navigate to="/login" replace />;

  return <Login access={access} onRetry={() => {
    setAccess("checking");
    setAttempt(value => value + 1);
  }} />;
}

function AdminShell() {
  return <AdminLayout><Outlet /></AdminLayout>;
}

function PasswordRecovery() {
  return <ParticipantLogin recovery />;
}

export default function App() {
  return (
    <BrowserRouter>
      <Routes>
        <Route path="/" element={<Landing />} />
        <Route path="/entrar" element={<ParticipantLogin />} />
        <Route path="/esqueci-senha" element={<PasswordRecovery />} />
        <Route path="/cadastro" element={<ParticipantRegister />} />
        <Route path="/meu-cadastro" element={<ParticipantProfile />} />
        <Route path="/terms" element={<LegalPage kind="terms" />} />
        <Route path="/privacy" element={<LegalPage kind="privacy" />} />
        <Route element={<ProtectedAdmin />}>
          <Route path="/login" element={<Navigate to="/admin/knowledge" replace />} />
          <Route element={<AdminShell />}>
            <Route path="/admin/knowledge" element={<AdminKnowledgeBase />} />
            <Route path="/admin/cadastros" element={<AdminCadastros />} />
          </Route>
        </Route>
        <Route path="*" element={<Navigate to="/" replace />} />
      </Routes>
      <EloChatLauncher />
    </BrowserRouter>
  );
}
