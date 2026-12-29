import { describe, expect, it } from 'vitest';
import {
  PENDING_LOGIN_KEY,
  PENDING_LOGIN_TTL_MS,
  clearPendingLogin,
  readPendingLogin,
  savePendingLogin,
} from './pendingLogin';

function memoryStorage() {
  const data = new Map<string, string>();
  return {
    getItem: (key: string) => data.get(key) ?? null,
    setItem: (key: string, value: string) => {
      data.set(key, value);
    },
    removeItem: (key: string) => {
      data.delete(key);
    },
  };
}

describe('pending login state', () => {
  it('saves and reads the pending email within the OTP expiry window', () => {
    const storage = memoryStorage();
    savePendingLogin(storage, 'wife@example.com', 1000);
    expect(readPendingLogin(storage, 1000 + PENDING_LOGIN_TTL_MS - 1)).toEqual({
      email: 'wife@example.com',
      sentAt: 1000,
    });
  });

  it('drops and clears expired pending state', () => {
    const storage = memoryStorage();
    savePendingLogin(storage, 'wife@example.com', 1000);
    expect(readPendingLogin(storage, 1000 + PENDING_LOGIN_TTL_MS)).toBeNull();
    expect(storage.getItem(PENDING_LOGIN_KEY)).toBeNull();
  });

  it('drops malformed state', () => {
    const storage = memoryStorage();
    storage.setItem(PENDING_LOGIN_KEY, '{nope');
    expect(readPendingLogin(storage)).toBeNull();
    expect(storage.getItem(PENDING_LOGIN_KEY)).toBeNull();
  });

  it('clears on use a different email / successful sign-in', () => {
    const storage = memoryStorage();
    savePendingLogin(storage, 'wife@example.com', 1000);
    clearPendingLogin(storage);
    expect(readPendingLogin(storage, 1001)).toBeNull();
  });
});
