const LOOPBACK_HOSTS = new Set(['localhost', '127.0.0.1', '::1', '[::1]']);

export function isDevLoginEnabled(input: {
  dev: boolean;
  flag: string | undefined;
  hostname: string;
}): boolean {
  return input.dev && input.flag === 'true' && LOOPBACK_HOSTS.has(input.hostname.toLowerCase());
}

/**
 * Passwordless email login exists only under the local Vite dev server and
 * only when explicitly enabled in .env.local. Production builds always hide it.
 */
export const devLoginEnabled = isDevLoginEnabled({
  dev: import.meta.env.DEV,
  flag: import.meta.env.VITE_DEV_LOGIN,
  hostname: typeof window === 'undefined' ? '' : window.location.hostname,
});
