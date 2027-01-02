// @vitest-environment jsdom
import '@testing-library/jest-dom/vitest';
import { render } from '@testing-library/react';
import { describe, expect, it, vi } from 'vitest';
import { DevUserSwitcher } from './DevUserSwitcher';

const mocks = vi.hoisted(() => ({ fetchDevUsers: vi.fn() }));
vi.mock('../app/AuthProvider', () => ({
  useAuth: () => ({ profile: null, signOut: vi.fn() }),
}));
vi.mock('../lib/auth/devLogin', () => ({ devLoginEnabled: false }));
vi.mock('../lib/supabase/client', () => ({
  supabase: { auth: { verifyOtp: vi.fn() } },
}));
vi.mock('./devUserSwitch', () => ({
  fetchDevUsers: mocks.fetchDevUsers,
  requestDevLoginToken: vi.fn(),
  switchDevUser: vi.fn(),
}));

describe('DevUserSwitcher disabled', () => {
  it('renders nothing and does not fetch when dev login is disabled', () => {
    const { container } = render(<DevUserSwitcher />);
    expect(container).toBeEmptyDOMElement();
    expect(mocks.fetchDevUsers).not.toHaveBeenCalled();
  });
});
