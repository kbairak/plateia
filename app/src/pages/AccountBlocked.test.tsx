// @vitest-environment jsdom
import '@testing-library/jest-dom/vitest';
import { render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import { api } from '../lib/api';
import AccountBlocked from './AccountBlocked';

const mocks = vi.hoisted(() => ({
  standing: {
    standing: 'suspended' as 'active' | 'suspended' | 'banned',
    suspended_until: '2027-02-01T10:00:00Z' as string | null,
  },
  refreshStanding: vi.fn(async () => undefined),
  signOut: vi.fn(async () => undefined),
  deleteMyAccount: vi.fn(async () => undefined),
}));

vi.mock('../app/AuthProvider', () => ({
  useAuth: () => ({
    standing: mocks.standing,
    refreshStanding: mocks.refreshStanding,
    signOut: mocks.signOut,
  }),
}));
vi.mock('../lib/api', () => ({
  api: { deleteMyAccount: mocks.deleteMyAccount },
}));
vi.mock('react-i18next', () => ({
  useTranslation: () => ({
    t: (key: string, options?: { date?: string }) =>
      options?.date ? `${key}:${options.date}` : key,
    i18n: { language: 'en' },
  }),
}));

beforeEach(() => {
  vi.clearAllMocks();
  mocks.standing.standing = 'suspended';
  mocks.standing.suspended_until = '2027-02-01T10:00:00Z';
});

describe('AccountBlocked', () => {
  it('shows suspension expiry and checks access', async () => {
    const user = userEvent.setup();
    render(<AccountBlocked />);
    expect(screen.getByRole('heading', { name: 'accountBlocked.suspendedTitle' })).toBeInTheDocument();
    expect(screen.getByText(/accountBlocked\.suspendedBody:/)).toBeInTheDocument();

    await user.click(screen.getByRole('button', { name: 'accountBlocked.checkAccess' }));
    expect(mocks.refreshStanding).toHaveBeenCalledTimes(1);
    expect(await screen.findByRole('button', { name: 'accountBlocked.checkAccess' })).toBeEnabled();
  });

  it('shows banned state and signs out', async () => {
    const user = userEvent.setup();
    mocks.standing.standing = 'banned';
    mocks.standing.suspended_until = null;
    render(<AccountBlocked />);
    expect(screen.getByRole('heading', { name: 'accountBlocked.bannedTitle' })).toBeInTheDocument();
    expect(screen.queryByText(/suspendedBody/)).not.toBeInTheDocument();
    await user.click(screen.getByRole('button', { name: 'settings.signOut' }));
    expect(mocks.signOut).toHaveBeenCalled();
  });

  it('deletes the restricted account after confirmation', async () => {
    const user = userEvent.setup();
    mocks.standing.standing = 'banned';
    mocks.standing.suspended_until = null;
    render(<AccountBlocked />);
    await user.click(screen.getByRole('button', { name: 'settings.deleteAccount' }));
    const dialog = screen.getByRole('dialog');
    expect(dialog).toHaveTextContent('settings.deleteTitle');
    await user.click(screen.getByRole('button', { name: 'settings.deleteButton' }));
    await waitFor(() => expect(api.deleteMyAccount).toHaveBeenCalledTimes(1));
    expect(mocks.signOut).toHaveBeenCalled();
  });
});
