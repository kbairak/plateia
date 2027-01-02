/* eslint-disable react-refresh/only-export-components */
import {
  createContext,
  useCallback,
  useContext,
  useEffect,
  useMemo,
  useState,
  type ReactNode,
} from 'react';
import type { Session, User } from '@supabase/supabase-js';
import { supabase } from '../lib/supabase/client';
import { api, isAccountRestrictedError } from '../lib/api';
import { syncAppBadge } from '../lib/push/badge';
import { clearPushNotifications, removePushSubscriptionOnSignOut } from '../lib/push/notifications';
import type { AccountStandingInfo, Profile } from '../lib/types';

async function clearPushState(): Promise<void> {
  await removePushSubscriptionOnSignOut();
  await syncAppBadge(0);
  await clearPushNotifications();
}

interface AuthState {
  session: Session | null;
  user: User | null;
  profile: Profile | null;
  standing: AccountStandingInfo | null;
  loading: boolean;
  refreshProfile: () => Promise<void>;
  refreshStanding: () => Promise<void>;
  signOut: () => Promise<void>;
}

const AuthContext = createContext<AuthState | undefined>(undefined);

export function AuthProvider({ children }: { children: ReactNode }) {
  const [session, setSession] = useState<Session | null>(null);
  const [profile, setProfile] = useState<Profile | null>(null);
  const [standing, setStanding] = useState<AccountStandingInfo | null>(null);
  const [loading, setLoading] = useState(true);
  const [profileLoading, setProfileLoading] = useState(false);

  const refreshProfile = useCallback(async () => {
    try {
      setProfile(await api.getMyProfile());
    } catch (error) {
      if (isAccountRestrictedError(error)) {
        try {
          setStanding(await api.getMyAccountStanding());
        } catch {
          // Keep the existing standing state if the follow-up read fails.
        }
        setProfile(null);
        return;
      }
      setProfile(null);
    }
  }, []);

  const loadAccountState = useCallback(async () => {
    const info = await api.getMyAccountStanding();
    setStanding(info);
    if (info.standing === 'active') {
      await refreshProfile();
    } else {
      setProfile(null);
    }
  }, [refreshProfile]);

  const refreshStanding = useCallback(async () => {
    await loadAccountState();
  }, [loadAccountState]);

  useEffect(() => {
    let active = true;

    const init = async () => {
      try {
        const { data } = await supabase.auth.getSession();
        if (!active) return;
        const current = data.session;
        if (!current) {
          setSession(null);
          setStanding(null);
          return;
        }
        // getSession only reads the JWT from storage; it never asks the server.
        // A token can outlive its user (account deleted, or the database was
        // reset), which leaves the app thinking you're signed in while every
        // query returns nothing. Validate server-side and drop a dead session so
        // the router sends you back to /login instead of trapping you in onboarding.
        const { data: userData, error } = await supabase.auth.getUser();
        if (!active) return;
        const dead =
          (error && (error.status === 401 || error.status === 403)) || (!error && !userData.user);
        if (dead) {
          await clearPushState();
          await supabase.auth.signOut();
          return;
        }
        setSession(current);
        try {
          await loadAccountState();
        } catch {
          if (!active) return;
          await refreshProfile();
        }
      } finally {
        if (active) setLoading(false);
      }
    };

    void init();

    const { data: sub } = supabase.auth.onAuthStateChange((_event, next) => {
      setSession(next);
      if (next) {
        // Wait for the standing/profile lookup before routing: otherwise an
        // existing user briefly has profile null and gets sent to onboarding.
        setProfileLoading(true);
        void loadAccountState()
          .catch(() => refreshProfile())
          .finally(() => {
            if (active) setProfileLoading(false);
          });
      } else {
        setProfile(null);
        setStanding(null);
        setProfileLoading(false);
      }
    });

    const onAccountRestricted = () => {
      void refreshStanding().catch(() => {
        setProfile(null);
      });
    };
    window.addEventListener('plateia:account-restricted', onAccountRestricted);

    return () => {
      active = false;
      window.removeEventListener('plateia:account-restricted', onAccountRestricted);
      sub.subscription.unsubscribe();
    };
  }, [loadAccountState, refreshProfile, refreshStanding]);

  const value = useMemo<AuthState>(
    () => ({
      session,
      user: session?.user ?? null,
      profile,
      standing,
      loading: loading || profileLoading,
      refreshProfile,
      refreshStanding,
      signOut: async () => {
        try {
          await clearPushState();
        } catch {
          // Local sign-out must complete even if push cleanup RPCs fail.
        } finally {
          await supabase.auth.signOut();
        }
      },
    }),
    [session, profile, standing, loading, profileLoading, refreshProfile, refreshStanding],
  );

  return <AuthContext.Provider value={value}>{children}</AuthContext.Provider>;
}

export function useAuth(): AuthState {
  const ctx = useContext(AuthContext);
  if (!ctx) throw new Error('useAuth must be used within AuthProvider');
  return ctx;
}
