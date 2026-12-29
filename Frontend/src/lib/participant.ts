export function messageFromError(error: unknown, fallback: string) {
  if (error && typeof error === "object" && "message" in error) {
    const message = String((error as { message?: unknown }).message || "").trim();
    if (message) return message;
  }
  return fallback;
}

export const PASSWORD_MIN_LENGTH = 10;
export const RESEND_SECONDS = 60;

export const passwordRequirements = [
  { valid: (password: string) => password.length >= PASSWORD_MIN_LENGTH, label: `Pelo menos ${PASSWORD_MIN_LENGTH} caracteres`, error: `A senha deve ter pelo menos ${PASSWORD_MIN_LENGTH} caracteres.` },
  { valid: (password: string) => /[a-z]/.test(password), label: "Uma letra minúscula", error: "A senha deve ter pelo menos uma letra minúscula." },
  { valid: (password: string) => /[A-Z]/.test(password), label: "Uma letra maiúscula", error: "A senha deve ter pelo menos uma letra maiúscula." },
  { valid: (password: string) => /\d/.test(password), label: "Um número", error: "A senha deve ter pelo menos um número." },
  { valid: (password: string) => /[^A-Za-z0-9]/.test(password), label: "Um símbolo", error: "A senha deve ter pelo menos um símbolo." },
];

export function validateStrongPassword(password: string) {
  return passwordRequirements.find((rule) => !rule.valid(password))?.error ?? "";
}

export function participantAuthError(error: { code?: string; status?: number }, fallback: string) {
  switch (error.code) {
    case "otp_expired":
      return "O código está incorreto ou expirou. Confira o código ou solicite outro.";
    case "email_address_invalid":
      return "Digite um endereço de e-mail válido.";
    case "email_exists":
    case "user_already_exists":
      return "Este e-mail não está disponível. Confira o endereço ou escolha outro.";
    case "session_not_found":
    case "session_expired":
    case "reauthentication_needed":
    case "refresh_token_not_found":
      return "Para sua segurança, entre novamente e repita a operação.";
    case "invalid_credentials":
      return "E-mail ou senha inválidos.";
    case "invalid_current_password":
      return "Verifique a senha atual e tente novamente.";
    case "email_provider_disabled":
    case "signup_disabled":
    case "otp_disabled":
      return "O acesso por código está indisponível. Entre em contato com a equipe da Elo.";
    case "over_email_send_rate_limit":
    case "over_request_rate_limit":
      return "Muitas tentativas. Aguarde um pouco antes de tentar novamente.";
    case "weak_password":
      return "Escolha outra senha que atenda aos requisitos abaixo.";
    case "same_password":
      return "Escolha uma senha diferente da atual.";
    default:
      return error.status === 429 ? "Muitas tentativas. Aguarde um pouco antes de tentar novamente." : fallback;
  }
}

