import type { ReactNode } from "react";
import { Link } from "react-router-dom";
import ConnectLogo from "./ConnectLogo";
import EloAnimatedBackground from "./EloAnimatedBackground";

export default function ParticipantShell({
  title,
  subtitle,
  children,
  eyebrow = "Área do participante",
  backLabel = "Voltar para a Elo",
}: {
  title: string;
  subtitle: string;
  children: ReactNode;
  eyebrow?: string;
  backLabel?: string;
}) {
  return (
    <main className="participant-portal">
      <EloAnimatedBackground />

      <header className="participant-portal__header">
        <ConnectLogo />
        <Link to="/" className="participant-portal__back">← {backLabel}</Link>
      </header>

      <div className="participant-portal__content">
        <section className="participant-card">
          <header className="participant-card__heading">
            <p>{eyebrow}</p>
            <h1>{title}</h1>
            <span>{subtitle}</span>
          </header>
          <div className="participant-card__body">{children}</div>
        </section>
      </div>
    </main>
  );
}

