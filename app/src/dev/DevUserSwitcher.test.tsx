// @vitest-environment jsdom
import '@testing-library/jest-dom/vitest';
import { render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import { DevUserSwitcher } from './DevUserSwitcher';

const mocks = vi.hoisted(() => ({
  auth: {
    profile: { handle: 'alice' } as { handle: string } | null,
    signOut: vi.fn(async () => undefined),
  },
  fetchDevUsers: vi.fn(),
  requestDevLoginToken: vi.fn(),
  switchDevUser: vi.fn(),
  verifyOtp: vi.fn(),
}));

vi.mock('../app/AuthProvider', () => ({
  useAuth: () => ({ profile: mocks.auth.profile, signOut: mocks.auth.signOut }),
}));
vi.mock('../lib/auth/devLogin', () => ({ devLoginEnabled: true }));
vi.mock('../lib/supabase/client', () => ({
  supabase: { auth: { verifyOtp: mocks.verifyOtp } },
}));
vi.mock('./devUserSwitch', () => ({
  fetchDevUsers: mocks.fetchDevUsers,
  requestDevLoginToken: mocks.requestDevLoginToken,
  switchDevUser: mocks.switchDevUser,
}));

beforeEach(() => {
  vi.clearAllMocks();
  mocks.auth.profile = { handle: 'alice' };
  mocks.fetchDevUsers.mockResolvedValue([
    { email: 'alice@example.com', handle: 'alice' },
    { email: 'bob@example.com', handle: 'bob' },
  ]);
});

describe('DevUserSwitcher', () => {
  it('shows handles with current user selected and ignores selecting current user', async () => {
    const user = userEvent.setup();
    render(<DevUserSwitcher />);
    const trigger = await screen.findByRole('button', { name: 'Switch development user' });
    expect(trigger).toHaveTextContent('@alice');
    expect(screen.queryByRole('listbox')).not.toBeInTheDocument();

    await user.click(trigger);
    expect(screen.getByRole('option', { name: '@alice' })).toBeInTheDocument();
    expect(screen.getByRole('option', { name: '@bob' })).toBeInTheDocument();
    await user.click(screen.getByRole('option', { name: '@alice' }));
    expect(mocks.switchDevUser).not.toHaveBeenCalled();
    expect(screen.queryByRole('listbox')).not.toBeInTheDocument();
  });

  it('switches to selected user and reports failures inline', async () => {
    const user = userEvent.setup();
    mocks.switchDevUser.mockRejectedValueOnce(new Error('failed'));
    render(<DevUserSwitcher />);
    const trigger = await screen.findByRole('button', { name: 'Switch development user' });
    await user.click(trigger);
    await user.click(screen.getByRole('option', { name: '@bob' }));

    await waitFor(() => expect(mocks.switchDevUser).toHaveBeenCalledTimes(1));
    const options = mocks.switchDevUser.mock.calls[0][0] as {
      email: string;
      requestToken: unknown;
      signOut: () => Promise<void>;
      verifyOtp: unknown;
      navigate: unknown;
    };
    expect(options.email).toBe('bob@example.com');
    expect(typeof options.requestToken).toBe('function');
    expect(typeof options.verifyOtp).toBe('function');
    expect(typeof options.navigate).toBe('function');
    await options.signOut();
    expect(mocks.auth.signOut).toHaveBeenCalled();

    expect(await screen.findByRole('alert')).toHaveTextContent(
      'Could not switch user. Try again.',
    );
    expect(trigger).toBeEnabled();
  });

  it('shows load error with retry and empty state', async () => {
    const user = userEvent.setup();
    mocks.fetchDevUsers.mockRejectedValueOnce(new Error('fail')).mockResolvedValueOnce([]);
    render(<DevUserSwitcher />);
    expect(await screen.findByRole('alert')).toHaveTextContent('Could not load dev users.');
    await user.click(screen.getByRole('button', { name: 'Retry' }));
    expect(await screen.findByText('No local users found.')).toBeInTheDocument();
    expect(mocks.fetchDevUsers).toHaveBeenCalledTimes(2);
  });
});
