import { useEffect, useState } from 'react';
import { useAuth } from '../app/AuthProvider';
import { devLoginEnabled } from '../lib/auth/devLogin';
import { supabase } from '../lib/supabase/client';
import {
  fetchDevUsers,
  requestDevLoginToken,
  switchDevUser,
  type DevUser,
} from './devUserSwitch';

export function DevUserSwitcher() {
  const { profile, signOut } = useAuth();
  const [users, setUsers] = useState<DevUser[]>([]);
  const [loading, setLoading] = useState(true);
  const [loadError, setLoadError] = useState(false);
  const [reloadKey, setReloadKey] = useState(0);
  const [switching, setSwitching] = useState(false);
  const [switchError, setSwitchError] = useState(false);
  const [menuOpen, setMenuOpen] = useState(false);

  useEffect(() => {
    if (!devLoginEnabled) return;
    let active = true;
    setLoading(true);
    setLoadError(false);
    fetchDevUsers()
      .then((rows) => {
        if (active) setUsers(rows);
      })
      .catch(() => {
        if (active) setLoadError(true);
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [reloadKey]);

  useEffect(() => {
    if (!menuOpen) return;
    function onKeyDown(event: KeyboardEvent) {
      if (event.key === 'Escape') setMenuOpen(false);
    }
    window.addEventListener('keydown', onKeyDown);
    return () => window.removeEventListener('keydown', onKeyDown);
  }, [menuOpen]);

  if (!devLoginEnabled) return null;

  const currentHandle = profile?.handle ?? '';
  const selectedHandle = users.some((user) => user.handle === currentHandle) ? currentHandle : '';

  async function handleChange(nextHandle: string) {
    if (!nextHandle || nextHandle === currentHandle || switching) return;
    const selected = users.find((user) => user.handle === nextHandle);
    if (!selected) return;
    setSwitching(true);
    setSwitchError(false);
    try {
      await switchDevUser({
        email: selected.email,
        requestToken: (email) => requestDevLoginToken(email),
        signOut: async () => {
          await signOut();
        },
        verifyOtp: (args) => supabase.auth.verifyOtp(args),
        navigate: () => {
          window.location.assign('/deck');
        },
      });
    } catch {
      setSwitching(false);
      setSwitchError(true);
    }
  }

  return (
    <div
      role="region"
      aria-label="Development user switcher"
      className="flex flex-wrap items-center gap-2 border-b border-amber-200 bg-amber-50 px-3 py-1.5 text-[11px] text-amber-950"
    >
      <span className="font-bold uppercase tracking-wide">Dev user</span>
      {loading ? (
        <span role="status">Loading users…</span>
      ) : loadError ? (
        <>
          <span role="alert">Could not load dev users.</span>
          <button
            type="button"
            className="font-semibold underline"
            onClick={() => setReloadKey((value) => value + 1)}
          >
            Retry
          </button>
        </>
      ) : users.length === 0 ? (
        <span>No local users found.</span>
      ) : (
        <div className="relative">
          <button
            type="button"
            aria-haspopup="listbox"
            aria-expanded={menuOpen}
            aria-label="Switch development user"
            disabled={switching}
            onClick={() => setMenuOpen((open) => !open)}
            className="max-w-[240px] rounded border border-amber-300 bg-white px-2 py-0.5 text-[11px] text-slate-900 disabled:opacity-60"
          >
            {selectedHandle ? `@${selectedHandle}` : 'Select user'}{' '}
            <span aria-hidden="true">▾</span>
          </button>
          {menuOpen && (
            <ul
              role="listbox"
              aria-label="Switch development user"
              className="absolute left-0 top-full z-50 mt-1 max-h-64 w-56 overflow-auto rounded border border-amber-300 bg-white p-1 shadow-lg"
            >
              {users.map((user, index) => (
                <li key={`${user.email}-${index}`}>
                  <button
                    type="button"
                    role="option"
                    aria-selected={user.handle === currentHandle}
                    disabled={switching}
                    onClick={() => {
                      setMenuOpen(false);
                      void handleChange(user.handle);
                    }}
                    className="block w-full rounded px-2 py-1 text-left text-[11px] text-slate-900 hover:bg-amber-50 disabled:opacity-50"
                  >
                    @{user.handle}
                  </button>
                </li>
              ))}
            </ul>
          )}
        </div>
      )}
      {switching && <span role="status">Switching…</span>}
      {switchError && (
        <span role="alert" className="font-semibold text-red-700">
          Could not switch user. Try again.
        </span>
      )}
    </div>
  );
}
