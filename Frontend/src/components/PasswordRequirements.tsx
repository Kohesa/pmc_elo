import { passwordRequirements } from "../lib/participant";

export default function PasswordRequirements({ password }: { password: string }) {
  return (
    <ul aria-label="Requisitos da senha" className="grid gap-1 rounded-xl bg-slate-50 p-3 text-xs sm:grid-cols-2">
      {passwordRequirements.map((rule) => {
        const valid = rule.valid(password);
        return <li key={rule.label} className={valid ? "font-bold text-emerald-800" : "text-slate-500"}>{valid ? "✓" : "○"} {rule.label}</li>;
      })}
    </ul>
  );
}
