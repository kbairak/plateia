import { describe, expect, it, vi } from 'vitest';
import {
  fetchDevUsers,
  requestDevLoginToken,
  switchDevUser,
  type DevLoginToken,
} from './devUserSwitch';

const token: DevLoginToken = { token_hash: 'hash', verification_type: 'magiclink' };

describe('dev user switching helpers', () => {
  it('parses dev users and validates token response', async () => {
    const fetchImpl: typeof fetch = vi
      .fn()
      .mockResolvedValueOnce(
        new Response(
          JSON.stringify({
            users: [
              { email: 'alice@example.com', handle: 'alice' },
              { email: '', handle: 'bad' },
            ],
          }),
          { status: 200 },
        ),
      )
      .mockResolvedValueOnce(
        new Response(JSON.stringify({ token_hash: 'hash', verification_type: 'magiclink' }), {
          status: 200,
        }),
      );
    expect(await fetchDevUsers(fetchImpl)).toEqual([
      { email: 'alice@example.com', handle: 'alice' },
    ]);
    expect(await requestDevLoginToken('alice@example.com', fetchImpl)).toEqual(token);
  });

  it('mints token before signing out and verifies before navigating', async () => {
    const events: string[] = [];
    await switchDevUser({
      email: 'alice@example.com',
      requestToken: async () => {
        events.push('token');
        return token;
      },
      signOut: async () => {
        events.push('signOut');
      },
      verifyOtp: async (args) => {
        events.push(`verify:${args.token_hash}:${args.type}`);
        return { error: null };
      },
      navigate: () => {
        events.push('navigate');
      },
    });
    expect(events).toEqual(['token', 'signOut', 'verify:hash:magiclink', 'navigate']);
  });

  it('preserves the current session when token minting fails', async () => {
    const signOut = vi.fn(async () => undefined);
    const navigate = vi.fn();
    await expect(
      switchDevUser({
        email: 'alice@example.com',
        requestToken: async () => {
          throw new Error('no token');
        },
        signOut,
        verifyOtp: async () => {
          throw new Error('should not verify');
        },
        navigate,
      }),
    ).rejects.toThrow('no token');
    expect(signOut).not.toHaveBeenCalled();
    expect(navigate).not.toHaveBeenCalled();
  });

  it('does not navigate when verification fails after sign-out', async () => {
    const navigate = vi.fn();
    await expect(
      switchDevUser({
        email: 'alice@example.com',
        requestToken: async () => token,
        signOut: async () => undefined,
        verifyOtp: async () => ({ error: new Error('bad token') }),
        navigate,
      }),
    ).rejects.toThrow('dev_switch_verify_failed');
    expect(navigate).not.toHaveBeenCalled();
  });
});
