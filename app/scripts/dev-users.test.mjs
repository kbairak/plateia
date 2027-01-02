import { describe, expect, it } from 'vitest';
import {
  devUsersForCount,
  parseDevUserCount,
  validateLocalDevConfig,
} from './dev-users.mjs';

describe('dev-users script helpers', () => {
  it('parses default and bounded counts', () => {
    expect(parseDevUserCount(undefined)).toBe(3);
    expect(parseDevUserCount('')).toBe(3);
    expect(parseDevUserCount('5')).toBe(5);
    expect(parseDevUserCount('26')).toBe(26);
    expect(() => parseDevUserCount('0')).toThrow(/1 to 26/);
    expect(() => parseDevUserCount('27')).toThrow(/1 to 26/);
    expect(() => parseDevUserCount('1.5')).toThrow(/1 to 26/);
    expect(() => parseDevUserCount('abc')).toThrow(/1 to 26/);
  });

  it('generates handles/emails a-z with a as moderator', () => {
    expect(devUsersForCount(3)).toEqual([
      { handle: 'a', email: 'a@gmail.com', moderator: true },
      { handle: 'b', email: 'b@gmail.com', moderator: false },
      { handle: 'c', email: 'c@gmail.com', moderator: false },
    ]);
    expect(devUsersForCount(26).at(-1)).toEqual({
      handle: 'z',
      email: 'z@gmail.com',
      moderator: false,
    });
  });

  it('only allows local dev configuration', () => {
    expect(() => validateLocalDevConfig({ NODE_ENV: 'production' })).toThrow(/development/);
    expect(() =>
      validateLocalDevConfig({
        VITE_DEV_LOGIN: 'false',
        VITE_SUPABASE_URL: 'http://127.0.0.1:54321',
        SUPABASE_SERVICE_ROLE_KEY: 'key',
      }),
    ).toThrow(/VITE_DEV_LOGIN=true/);
    expect(() =>
      validateLocalDevConfig({
        VITE_DEV_LOGIN: 'true',
        VITE_SUPABASE_URL: 'https://example.supabase.co',
        SUPABASE_SERVICE_ROLE_KEY: 'key',
      }),
    ).toThrow(/local Supabase/);
    expect(() =>
      validateLocalDevConfig({
        VITE_DEV_LOGIN: 'true',
        VITE_SUPABASE_URL: 'http://127.0.0.1:54321',
      }),
    ).toThrow(/SUPABASE_SERVICE_ROLE_KEY/);
    expect(
      validateLocalDevConfig({
        VITE_DEV_LOGIN: 'true',
        VITE_SUPABASE_URL: 'http://127.0.0.1:54321',
        SUPABASE_SERVICE_ROLE_KEY: 'key',
      }),
    ).toEqual({ supabaseUrl: 'http://127.0.0.1:54321', serviceRoleKey: 'key' });
  });
});
