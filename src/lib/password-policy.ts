// Supabase Auth's lower_upper_letters_digits_symbols policy accepts these ASCII symbols.
const SUPPORTED_PASSWORD_SYMBOLS = new Set("!@#$%^&*()_+-=[]{};'\\:\"|<>?,./`~");

export const SUPABASE_PASSWORD_REQUIREMENTS = [
  { label: "At least 8 characters", test: (value: string) => value.length >= 8 },
  { label: "One lowercase letter", test: (value: string) => /[a-z]/.test(value) },
  { label: "One uppercase letter", test: (value: string) => /[A-Z]/.test(value) },
  { label: "One number", test: (value: string) => /[0-9]/.test(value) },
  {
    label: "One supported special character",
    test: (value: string) => [...value].some((character) => SUPPORTED_PASSWORD_SYMBOLS.has(character)),
  },
];

export function meetsPasswordRequirements(value: string) {
  return SUPABASE_PASSWORD_REQUIREMENTS.every((requirement) => requirement.test(value));
}
