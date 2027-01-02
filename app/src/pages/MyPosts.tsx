import { useCallback, useEffect, useState } from 'react';
import { useTranslation } from 'react-i18next';
import { useLocation, useNavigate } from 'react-router-dom';
import { api } from '../lib/api';
import type { MyPost } from '../lib/types';
import { chatsPostPath } from '../lib/domain/chats';
import { relativeTime } from '../lib/domain/posts';
import { labelForLanguage } from '../lib/domain/languages';
import { isMobileDevice } from '../lib/pwa/installPrompt';
import {
  currentPushAvailability,
  enableNotifications,
  shouldPromptNotificationsAfterFirstPost,
} from '../lib/push/notifications';
import { Banner, Button, EmptyState, Sheet, Splash } from '../components/ui';

export default function MyPosts() {
  const { t, i18n } = useTranslation();
  const navigate = useNavigate();
  const location = useLocation();
  const [justPublished] = useState(
    () => Boolean((location.state as { justPublished?: boolean } | null)?.justPublished),
  );
  const [posts, setPosts] = useState<MyPost[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [busyId, setBusyId] = useState<string | null>(null);
  const [showNotificationPrompt, setShowNotificationPrompt] = useState(false);
  const [notificationBusy, setNotificationBusy] = useState(false);
  const [notificationError, setNotificationError] = useState<string | null>(null);

  const load = useCallback(async () => {
    setLoading(true);
    try {
      setPosts(await api.getMyPosts());
      setError(null);
    } catch {
      setError(t('myPosts.errorLoad'));
    } finally {
      setLoading(false);
    }
  }, [t]);

  useEffect(() => {
    void load();
  }, [load]);

  // Consume the just-published navigation state so a back/reload cannot show
  // the first-post notification prompt again.
  useEffect(() => {
    if (!justPublished) return;
    navigate('/posts/mine', { replace: true, state: null });
  }, [justPublished, navigate]);

  useEffect(() => {
    if (loading || !justPublished || posts.length !== 1) return;
    const availability = currentPushAvailability();
    const mobile = isMobileDevice({
      userAgent: navigator.userAgent,
      userAgentData: (navigator as Navigator & { userAgentData?: { mobile?: boolean } })
        .userAgentData,
      maxTouchPoints: navigator.maxTouchPoints,
    });
    if (
      shouldPromptNotificationsAfterFirstPost({
        postCount: posts.length,
        mobile,
        availability,
        permission: 'Notification' in window ? Notification.permission : null,
      })
    ) {
      setShowNotificationPrompt(true);
    }
  }, [loading, justPublished, posts.length]);

  function dismissNotificationPrompt() {
    setShowNotificationPrompt(false);
    setNotificationError(null);
  }

  async function turnOnNotifications() {
    setNotificationBusy(true);
    setNotificationError(null);
    const result = await enableNotifications();
    setNotificationBusy(false);
    if (result.ok) {
      setShowNotificationPrompt(false);
      return;
    }
    if (result.reason === 'denied') {
      setNotificationError(t('myPosts.notificationsBlocked'));
    } else {
      setNotificationError(t('myPosts.notificationsError'));
    }
  }

  async function close(postId: string) {
    setBusyId(postId);
    try {
      await api.closePost(postId);
      setPosts((prev) => prev.map((p) => (p.id === postId ? { ...p, status: 'closed' } : p)));
    } catch {
      setError(t('myPosts.errorClose'));
    } finally {
      setBusyId(null);
    }
  }

  async function toggleNsfw(post: MyPost) {
    setBusyId(post.id);
    setError(null);
    const next = !post.nsfw;
    try {
      await api.setPostNsfw(post.id, next);
      setPosts((prev) => prev.map((p) => (p.id === post.id ? { ...p, nsfw: next } : p)));
    } catch {
      setError(t('myPosts.errorNsfw'));
    } finally {
      setBusyId(null);
    }
  }

  async function openGroupChat(postId: string) {
    setBusyId(postId);
    setError(null);
    try {
      const threadId = await api.ensurePostGroup(postId);
      navigate(`/chats/${threadId}`);
    } catch {
      setError(t('myPosts.errorGroup'));
    } finally {
      setBusyId(null);
    }
  }

  if (loading) return <Splash label={t('myPosts.loading')} />;

  return (
    <div className="p-4">
      <div className="mb-4 flex items-center justify-between">
        <h2 className="text-xs font-bold uppercase tracking-wider text-slate-500">{t('myPosts.title')}</h2>
        <button type="button" className="text-sm font-semibold text-teal-700" onClick={() => navigate('/post')}>
          {t('myPosts.newPost')}
        </button>
      </div>

      {error && <div className="mb-3"><Banner kind="error" onClose={() => setError(null)}>{error}</Banner></div>}

      <Sheet open={showNotificationPrompt} onClose={dismissNotificationPrompt}>
        <h3 className="mb-1 text-base font-bold">{t('myPosts.notificationTitle')}</h3>
        <p className="mb-4 text-sm leading-relaxed text-slate-600">
          {t('myPosts.notificationBody')}
        </p>
        {notificationError && (
          <div className="mb-3">
            <Banner kind="error" onClose={() => setNotificationError(null)}>
              {notificationError}
            </Banner>
          </div>
        )}
        <div className="flex flex-col gap-2">
          <Button
            className="w-full"
            disabled={notificationBusy}
            onClick={() => void turnOnNotifications()}
          >
            {notificationBusy ? t('myPosts.turningOn') : t('myPosts.turnOn')}
          </Button>
          <Button variant="ghost" className="w-full" onClick={dismissNotificationPrompt}>
            {t('myPosts.notNow')}
          </Button>
        </div>
      </Sheet>

      {posts.length === 0 ? (
        <EmptyState title={t('myPosts.emptyTitle')} hint={t('myPosts.emptyHint')} />
      ) : (
        <ul className="space-y-3">
          {posts.map((post) => {
            const expired =
              post.status === 'expired' || new Date(post.expires_at).getTime() <= Date.now();
            return (
              <li key={post.id} className="rounded-2xl border border-slate-200 bg-white p-4">
                <p className="mb-2 break-words text-[15px] font-semibold leading-snug">{post.text}</p>
                <div className="flex flex-wrap items-center gap-1.5 text-[11px] font-bold">
                  <span className="rounded-full bg-slate-100 px-2 py-0.5 text-slate-600">
                    {post.is_remote ? t('myPosts.remote') : (post.area_label ?? t('myPosts.local'))}
                  </span>
                  <span className="rounded-full bg-blue-50 px-2 py-0.5 text-blue-700">{labelForLanguage(post.lang)}</span>
                  {post.nsfw && <span className="rounded-full bg-red-50 px-2 py-0.5 text-red-700">{t('myPosts.nsfw')}</span>}
                  <span className="rounded-full bg-slate-100 px-2 py-0.5 text-slate-600">
                    {t(`postStatus.${post.status}`)} · {post.status === 'open' ? t('postStatus.expires', { time: relativeTime(post.expires_at, Date.now(), i18n.language) }) : t(`postStatus.${post.status}`)}
                  </span>
                  {post.moderation_hidden && (
                    <span className="rounded-full bg-amber-100 px-2 py-0.5 text-amber-900">
                      {t('myPosts.removedByModeration')}
                    </span>
                  )}
                </div>
                <div className="mt-3 flex flex-wrap items-center gap-3">
                  <div>
                    <div className="text-xl font-extrabold">{post.interested_count}</div>
                    <div className="text-[11px] text-slate-500">{t('myPosts.interested')}</div>
                  </div>
                  <div className="flex-1" />
                  <div className="flex flex-wrap justify-end gap-2">
                    {!post.moderation_hidden && !expired && (
                      <Button
                        size="sm"
                        variant="ghost"
                        disabled={busyId === post.id}
                        onClick={() => void openGroupChat(post.id)}
                      >
                        {t('myPosts.groupChat')}
                      </Button>
                    )}
                    <Button
                      size="sm"
                      variant="ghost"
                      onClick={() => navigate(chatsPostPath(post.id))}
                    >
                      {t('myPosts.openChats')}
                    </Button>
                    {!post.moderation_hidden && (
                      <Button
                        size="sm"
                        variant="ghost"
                        disabled={busyId === post.id}
                        onClick={() => void toggleNsfw(post)}
                      >
                        {post.nsfw ? t('myPosts.unmarkNsfw') : t('myPosts.markNsfw')}
                      </Button>
                    )}
                    {!post.moderation_hidden && !expired && post.status === 'open' && (
                      <Button size="sm" variant="ghost" disabled={busyId === post.id} onClick={() => void close(post.id)}>
                        {t('myPosts.close')}
                      </Button>
                    )}
                  </div>
                </div>
              </li>
            );
          })}
        </ul>
      )}
    </div>
  );
}
