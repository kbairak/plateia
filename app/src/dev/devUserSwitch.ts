export interface DevUser {
  email: string;
  handle: string;
}

export interface DevLoginToken {
  token_hash: string;
  verification_type: 'magiclink' | 'signup';
}

export async function fetchDevUsers(fetchImpl: typeof fetch = fetch): Promise<DevUser[]> {
  const response = await fetchImpl('/__dev-users', {
    headers: { accept: 'application/json' },
    cache: 'no-store',
  });
  if (!response.ok) {
    throw new Error(`dev_users_${response.status}`);
  }
  const payload = (await response.json()) as { users?: unknown } | null;
  if (!payload || !Array.isArray(payload.users)) {
    throw new Error('dev_users_invalid');
  }
  const users: DevUser[] = [];
  for (const raw of payload.users) {
    if (!raw || typeof raw !== 'object') continue;
    const user = raw as { email?: unknown; handle?: unknown };
    if (typeof user.email !== 'string' || typeof user.handle !== 'string') continue;
    if (!user.email || !user.handle) continue;
    users.push({ email: user.email, handle: user.handle });
  }
  return users;
}

export async function requestDevLoginToken(
  email: string,
  fetchImpl: typeof fetch = fetch,
): Promise<DevLoginToken> {
  const response = await fetchImpl('/__dev-login', {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ email }),
  });
  if (!response.ok) {
    throw new Error(`dev_login_${response.status}`);
  }
  const payload = (await response.json()) as {
    token_hash?: unknown;
    verification_type?: unknown;
  } | null;
  if (
    !payload ||
    typeof payload.token_hash !== 'string' ||
    !payload.token_hash ||
    (payload.verification_type !== 'magiclink' && payload.verification_type !== 'signup')
  ) {
    throw new Error('dev_login_invalid');
  }
  return {
    token_hash: payload.token_hash,
    verification_type: payload.verification_type,
  };
}

export async function switchDevUser(options: {
  email: string;
  requestToken: (email: string) => Promise<DevLoginToken>;
  signOut: () => Promise<void>;
  verifyOtp: (args: { token_hash: string; type: 'magiclink' | 'signup' }) => Promise<{
    error: unknown | null;
  }>;
  navigate: () => void;
}): Promise<void> {
  const token = await options.requestToken(options.email);
  await options.signOut();
  const result = await options.verifyOtp({
    token_hash: token.token_hash,
    type: token.verification_type,
  });
  if (result.error) {
    throw new Error('dev_switch_verify_failed');
  }
  options.navigate();
}
