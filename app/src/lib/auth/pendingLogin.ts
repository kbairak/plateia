export const PENDING_LOGIN_KEY = 'plateia.login.pending';
export const PENDING_LOGIN_TTL_MS = 60 * 60 * 1000;

export interface PendingLogin {
  email: string;
  sentAt: number;
}

interface StorageLike {
  getItem: (key: string) => string | null;
  setItem: (key: string, value: string) => void;
  removeItem: (key: string) => void;
}

export function readPendingLogin(
  storage: StorageLike,
  now: number = Date.now(),
): PendingLogin | null {
  try {
    const raw = storage.getItem(PENDING_LOGIN_KEY);
    if (!raw) return null;
    const parsed = JSON.parse(raw) as unknown;
    if (!parsed || typeof parsed !== 'object') {
      storage.removeItem(PENDING_LOGIN_KEY);
      return null;
    }
    const { email, sentAt } = parsed as { email?: unknown; sentAt?: unknown };
    if (
      typeof email !== 'string' ||
      !email.includes('@') ||
      typeof sentAt !== 'number' ||
      !Number.isFinite(sentAt) ||
      now - sentAt >= PENDING_LOGIN_TTL_MS
    ) {
      storage.removeItem(PENDING_LOGIN_KEY);
      return null;
    }
    return { email, sentAt };
  } catch {
    try {
      storage.removeItem(PENDING_LOGIN_KEY);
    } catch {
      // Storage unavailable; fall back to the in-memory form.
    }
    return null;
  }
}

export function savePendingLogin(
  storage: StorageLike,
  email: string,
  now: number = Date.now(),
): void {
  try {
    storage.setItem(PENDING_LOGIN_KEY, JSON.stringify({ email, sentAt: now }));
  } catch {
    // Storage unavailable; the current screen still works in memory.
  }
}

export function clearPendingLogin(storage: StorageLike): void {
  try {
    storage.removeItem(PENDING_LOGIN_KEY);
  } catch {
    // Storage unavailable; nothing to clear.
  }
}
