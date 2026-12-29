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
import { api } from '../lib/api';
import { syncAppBadge } from '../lib/push/badge';
import { clearPushNotifications, removePushSubscriptionOnSignOut } from '../lib/push/notifications';
import type { Profile } from '../lib/types';

async function clearPushState(): Promise<void> {
  await removePushSubscriptionOnSignOut();
  await syncAppBadge(0);
  await clearPushNotifications();
}

interface AuthState {
  session: Session | null;
  user: User | null;
  profile: Profile | null;
  loading: boolean;
  refreshProfile: () => Promise<void>;
  signOut: () => Promise<void>;
}

const AuthContext = createContext<AuthState | undefined>(undefined);

export function AuthProvider({ children }: { children: ReactNode }) {
  const [session, setSession] = useState<Session | null>(null);
  const [profile, setProfile] = useState<Profile | null>(null);
  const [loading, setLoading] = useState(true);
  const [profileLoading, setProfileLoading] = useState(false);

  const refreshProfile = useCallback(async () => {
    try {
      setProfile(await api.getMyProfile());
    } catch {
      setProfile(null);
    }
  }, []);

  useEffect(() => {
    let active = true;

    const init = async () => {
      try {
        const { data } = await supabase.auth.getSession();
        if (!active) return;
        const current = data.session;
        if (!current) {
          setSession(null);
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
        await refreshProfile();
      } finally {
        if (active) setLoading(false);
      }
    };

    void init();

    const { data: sub } = supabase.auth.onAuthStateChange((_event, next) => {
      setSession(next);
      if (next) {
        // Wait for the profile lookup before routing: otherwise an existing
        // user briefly has session set + profile null and gets sent to
        // onboarding.
        setProfileLoading(true);
        void refreshProfile().finally(() => {
          if (active) setProfileLoading(false);
        });
      } else {
        setProfile(null);
        setProfileLoading(false);
      }
    });

    return () => {
      active = false;
      sub.subscription.unsubscribe();
    };
  }, [refreshProfile]);

  const value = useMemo<AuthState>(
    () => ({
      session,
      user: session?.user ?? null,
      profile,
      loading: loading || profileLoading,
      refreshProfile,
      signOut: async () => {
        await clearPushState();
        await supabase.auth.signOut();
      },
    }),
    [session, profile, loading, profileLoading, refreshProfile],
  );

  return <AuthContext.Provider value={value}>{children}</AuthContext.Provider>;
}

export function useAuth(): AuthState {
  const ctx = useContext(AuthContext);
  if (!ctx) throw new Error('useAuth must be used within AuthProvider');
  return ctx;
}
