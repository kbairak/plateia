import { useEffect, useState } from 'react';
import { useTranslation } from 'react-i18next';
import { NavLink, Outlet, useLocation, useNavigate } from 'react-router-dom';
import { api } from '../lib/api';
import { supabase } from '../lib/supabase/client';
import { syncAppBadge } from '../lib/push/badge';
import { clearPushNotifications, refreshPushSubscription } from '../lib/push/notifications';
import { useAuth } from './AuthProvider';
import { InstallPrompt } from '../components/InstallPrompt';

type Badge = 'interested' | 'chats';

const ITEMS: { to: string; labelKey: string; badge?: Badge }[] = [
  { to: '/deck', labelKey: 'nav.deck' },
  { to: '/interested', labelKey: 'nav.interested', badge: 'interested' },
  { to: '/chats', labelKey: 'nav.chats', badge: 'chats' },
  { to: '/posts/mine', labelKey: 'nav.myPosts' },
  { to: '/settings', labelKey: 'nav.settings' },
];

export function AppLayout() {
  const { t } = useTranslation();
  const location = useLocation();
  const navigate = useNavigate();
  const { profile } = useAuth();
  const [count, setCount] = useState(0);
  const [unreadChats, setUnreadChats] = useState(0);

  useEffect(() => {
    let active = true;
    const refresh = () => {
      api
        .countInterested()
        .then((n) => {
          if (active) setCount(n);
        })
        .catch(() => {});
    };
    refresh();
    window.addEventListener('plateia:interested', refresh);
    return () => {
      active = false;
      window.removeEventListener('plateia:interested', refresh);
    };
  }, [location.pathname]);

  useEffect(() => {
    let active = true;
    const refresh = () => {
      api
        .countUnreadThreads()
        .then((n) => {
          if (active) {
            setUnreadChats(n);
            void syncAppBadge(n);
          }
        })
        .catch(() => {});
    };
    refresh();
    window.addEventListener('plateia:chats', refresh);
    return () => {
      active = false;
      window.removeEventListener('plateia:chats', refresh);
    };
  }, [location.pathname]);

  // One realtime subscription for the whole shell: `messages` is
  // participant-scoped by RLS, so any insert we receive may change the unread
  // counts. Pinging the event keeps the badge and the Chats list in sync.
  useEffect(() => {
    const channel = supabase
      .channel('chats:badge')
      .on('postgres_changes', { event: 'INSERT', schema: 'public', table: 'messages' }, (payload) => {
        // Forward the row itself: Chats updates a thread it already holds, and
        // only falls back to a merged refetch for threads it hasn't loaded.
        const row = payload.new as {
          thread_id?: string;
          sender_id?: string;
          body?: string;
          created_at?: string;
        };
        window.dispatchEvent(new CustomEvent('plateia:chats', { detail: row }));
      })
      .subscribe();
    return () => {
      void supabase.removeChannel(channel);
    };
  }, []);

  useEffect(() => {
    if (!profile?.id) return;
    const refresh = () => {
      if (document.visibilityState === 'visible') void refreshPushSubscription();
    };
    refresh();
    document.addEventListener('visibilitychange', refresh);
    return () => document.removeEventListener('visibilitychange', refresh);
  }, [profile?.id]);

  // Clear a stale summary notification when the app is foregrounded or the
  // user opens Chats/a thread. Do not clear on ordinary unread refreshes: a
  // push arriving while the app is open elsewhere should still notify.
  useEffect(() => {
    const clear = () => {
      if (document.visibilityState === 'visible') void clearPushNotifications();
    };
    clear();
    document.addEventListener('visibilitychange', clear);
    return () => document.removeEventListener('visibilitychange', clear);
  }, []);

  useEffect(() => {
    if (location.pathname === '/chats' || location.pathname.startsWith('/chats/')) {
      void clearPushNotifications();
    }
  }, [location.pathname]);

  const badgeCount = (key?: Badge) =>
    key === 'interested' ? count : key === 'chats' ? unreadChats : 0;

  // "My posts" is one section with two screens: the list and the composer, so the
  // nav item stays lit on both.
  const onComposer = location.pathname === '/post';
  const myPostsActive = location.pathname === '/posts/mine' || onComposer;
  // Screens that own the bottom of the screen (the composer's publish button, a
  // thread's message bar) would otherwise be covered by the FAB.
  const showFab = !onComposer && !location.pathname.startsWith('/chats/');

  return (
    <div className="mx-auto flex h-full max-w-md flex-col bg-slate-50">
      <header className="flex items-center gap-2 border-b border-slate-200 bg-white px-4 py-3">
        <div>
          <div className="text-[15px] font-extrabold leading-none">Plateia</div>
          <div className="text-[11px] text-slate-500">{t('app.tagline')}</div>
        </div>
        <div className="flex-1" />
        {profile && <span className="text-[12px] text-slate-500">@{profile.handle}</span>}
      </header>

      <main className="flex-1 overflow-y-auto overflow-x-clip">
        <Outlet />
      </main>

      <div className="relative">
        {/* Creating a post is the primary action, so it floats above the nav
            instead of taking a tab. Hidden where the screen owns the bottom
            (the composer, a chat thread). */}
        {showFab && (
          <button
            type="button"
            aria-label={t('nav.newPostAria')}
            onClick={() => navigate('/post')}
            className="absolute bottom-full right-4 z-10 mb-3 flex h-14 w-14 items-center justify-center rounded-full bg-teal-700 text-3xl font-light leading-none text-white shadow-lg transition active:scale-95"
          >
            +
          </button>
        )}

        <nav className="flex border-t border-slate-200 bg-white pb-[max(0.5rem,env(safe-area-inset-bottom))]">
          {ITEMS.map((item) => (
            <NavLink
              key={item.to}
              to={item.to}
              className={({ isActive }) =>
                `relative flex flex-1 flex-col items-center gap-1 pt-2 pb-0 text-[11px] font-semibold ${
                  (item.to === '/posts/mine' ? myPostsActive : isActive)
                    ? 'text-teal-700'
                    : 'text-slate-400'
                }`
              }
            >
              <span className="h-5 w-5 rounded-md bg-current opacity-20" />
              {t(item.labelKey)}
              {badgeCount(item.badge) > 0 && (
                <span className="absolute right-[22%] top-1 min-w-[18px] rounded-full bg-teal-700 px-1 text-center text-[11px] font-extrabold leading-[18px] text-white">
                  {badgeCount(item.badge)}
                </span>
              )}
            </NavLink>
          ))}
        </nav>
      </div>

      <InstallPrompt />
    </div>
  );
}
