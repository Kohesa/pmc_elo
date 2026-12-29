import { Link } from "react-router-dom";

export default function ConnectLogo() {
  return (
    <Link className="connect-brand" to="/">
      <img
        src="/elo-landing/connect.svg"
        alt="Connect — Conectando pessoas, fé e propósitos"
        width="984"
        height="193"
      />
    </Link>
  );
}
