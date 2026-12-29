import { useEffect, useState, type ReactNode } from "react";
import { Link, useNavigate } from "react-router-dom";
import type { User } from "@supabase/supabase-js";
import ParticipantCredentials from "../components/ParticipantCredentials";
import ParticipantShell from "../components/ParticipantShell";
import { supabase } from "../lib/supabase";

type Profile = { cadastrado: boolean; cadastro?: { nome: string; email: string; telefone: string; status: string }; empresa?: { nome: string; responsavel_contato?: string | null; responsavel_publico?: string | null; publicar_responsavel?: boolean; descricao_negocio: string; site?: string | null; telefone_publico?: string | null; telefone_contato?: string | null; email_contato?: string | null; publicado: boolean } | null; servicos?: Array<{ id: string; nome: string; descricao: string; publicado: boolean; status_indexacao: string }> };

export default function ParticipantProfile() {
  const navigate = useNavigate(); const [profile, setProfile] = useState<Profile | null>(null); const [error, setError] = useState("");
  const [user, setUser] = useState<User | null>(null);
  useEffect(() => {
    if (!supabase) return setError("O serviço de acesso está indisponível no momento.");
    const client = supabase;
    void (async () => {
      const { data: { user } } = await client.auth.getUser();
      if (!user) return navigate("/entrar", { replace: true });
      setUser(user);
      const { data, error: loadError } = await client.rpc("rpc_meu_cadastro");
      if (loadError) throw loadError;
      setProfile(data as Profile);
    })().catch(() => setError("Não foi possível carregar seu cadastro. Atualize a página e tente novamente."));
  }, [navigate]);
  const logout = async () => { await supabase?.auth.signOut({ scope: "local" }); navigate("/entrar", { replace: true }); };
  if (!profile && !error) return <ParticipantShell title="Meu cadastro" subtitle="Carregando os dados da sua empresa e dos serviços publicados na Elo."><div className="participant-loading" role="status"><span />Carregando cadastro...</div></ParticipantShell>;
  return <ParticipantShell title={profile?.cadastro?.nome || "Meu cadastro"} subtitle="Este espaço mostra os dados vinculados à sua identidade autenticada, independentemente do canal usado para conversar com a Elo.">
    {error && <p className="rounded-xl bg-red-50 p-4 text-sm font-semibold text-red-700">{error}</p>}
    {profile && !profile.cadastrado && <div className="rounded-2xl border border-slate-200 p-6"><p className="text-sm text-slate-600">Sua conta está autenticada, mas ainda não possui um cadastro concluído.</p><Link to="/cadastro" className="mt-4 inline-block rounded-xl bg-emerald-900 px-5 py-3 text-sm font-black text-white">Concluir cadastro</Link></div>}
    {profile?.cadastrado && <div className="space-y-5">
      <Card title="Identidade privada">
        <Row label="E-mail de acesso" value={user?.email} />
        <Row label="Telefone privado" value={profile.cadastro?.telefone} />
        <Row label="Situação" value={profile.cadastro?.status} />
      </Card>
      <Card title="Empresa">
        <Row label="Nome" value={profile.empresa?.nome} />
        <Row label="Responsável informado" value={profile.empresa?.responsavel_contato} />
        <Row label="Responsável nas pesquisas" value={profile.empresa?.publicado && profile.empresa.publicar_responsavel ? profile.empresa?.responsavel_publico : "Não publicado"} />
        <Row label="Descrição" value={profile.empresa?.descricao_negocio} />
        <Row label="Telefone comercial" value={profile.empresa?.telefone_contato} />
        <Row label="Telefone nas pesquisas" value={(profile.empresa?.publicado && profile.empresa.telefone_publico) || "Não publicado"} />
        <Row label="Site (privado)" value={profile.empresa?.site} />
        <Row label="E-mail comercial (privado)" value={profile.empresa?.email_contato} />
        <Row label="Publicação" value={profile.empresa?.publicado ? "Autorizada" : "Privada"} />
      </Card>
      <Card title="Serviços">
        {profile.servicos?.map((service) => <div key={service.id} className="border-b border-slate-100 py-3 last:border-0">
          <p className="font-black text-slate-900">{service.nome}</p>
          <p className="mt-1 text-sm leading-6 text-slate-600">{service.descricao}</p>
          <p className="mt-1 text-xs font-bold uppercase text-emerald-700">{!profile.empresa?.publicado || !service.publicado ? "Privado" : service.status_indexacao === "indexado" ? "Publicado" : service.status_indexacao === "erro" ? "Falha na publicação" : "Preparando publicação"}</p>
        </div>)}
      </Card>
      <Link to="/cadastro" className="inline-block rounded-xl bg-emerald-900 px-5 py-3 text-sm font-black text-white">Editar cadastro</Link>
    </div>}
    {profile && user && <ParticipantCredentials user={user} onChange={setUser} />}
    <button onClick={logout} className="mt-8 text-sm font-black text-slate-500">Sair</button>
  </ParticipantShell>;
}
function Card({ title, children }: { title: string; children: ReactNode }) { return <section className="rounded-2xl border border-slate-200 p-5"><h2 className="text-sm font-black uppercase tracking-wider text-emerald-900">{title}</h2><div className="mt-3">{children}</div></section>; }
function Row({ label, value }: { label: string; value?: string | null }) { return <div className="grid gap-1 border-b border-slate-100 py-2 sm:grid-cols-[180px_1fr]"><span className="text-xs font-black uppercase text-slate-400">{label}</span><span className="min-w-0 break-words text-sm text-slate-700">{value || "Não consta"}</span></div>; }

