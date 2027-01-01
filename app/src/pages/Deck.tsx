import { useCallback, useEffect, useState } from 'react';
import { useTranslation } from 'react-i18next';
import { api } from '../lib/api';
import type { DeckSort, DeckView, PostCard, Reach, SwipeDirection } from '../lib/types';
import {
  RADIUS_DEFAULT,
  RADIUS_MAX,
  RADIUS_MIN,
  isNearestValid,
} from '../lib/domain/deck';
import { useAuth } from '../app/AuthProvider';
import { LanguagePicker } from '../components/LanguagePicker';
import { SwipeCard } from '../components/deck/SwipeCard';
import { SwipeHelpOverlay } from '../components/deck/SwipeHelpOverlay';
import { PostList } from '../components/deck/PostList';
import { ReportSheet, type ReportTarget } from '../components/ReportSheet';
import { Banner, EmptyState, LoadMore, Segmented, Splash, Toggle } from '../components/ui';

/** After this much deck inactivity, hint the swipe gesture (card view only). */
const SWIPE_HELP_IDLE_MS = 15_000;

export default function Deck() {
  const { t } = useTranslation();
  const { profile } = useAuth();

  const [reach, setReach] = useState<Reach>('near');
  const [sort, setSort] = useState<DeckSort>('recent');
  const [radius, setRadius] = useState(RADIUS_DEFAULT);
  const [includeNsfw, setIncludeNsfw] = useState(() => localStorage.getItem('plateia.nsfw') === '1');
  const [view, setView] = useState<DeckView>('cards');
  const [languages, setLanguages] = useState<string[] | null>(null);
  const [langsInit, setLangsInit] = useState(false);

  const [posts, setPosts] = useState<PostCard[]>([]);
  // Cursor is tagged with the filter set it belongs to, so a page fetched under
  // one set of filters can never be appended after the filters change.
  const [cursorState, setCursorState] = useState<{ key: string; cursor: string | null }>({
    key: '',
    cursor: null,
  });
  const [loading, setLoading] = useState(true);
  const [loadingMore, setLoadingMore] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const [toast, setToast] = useState<string | null>(null);
  const [reportTarget, setReportTarget] = useState<ReportTarget | null>(null);
  const [undoPost, setUndoPost] = useState<PostCard | null>(null);
  const [helpOpen, setHelpOpen] = useState(false);
  const [activityAt, setActivityAt] = useState(() => Date.now());

  useEffect(() => {
    if (profile && !langsInit) {
      setLanguages(profile.languages.length ? profile.languages : null);
      setLangsInit(true);
    }
  }, [profile, langsInit]);

  useEffect(() => {
    if (reach === 'remote' && sort === 'nearest') setSort('recent');
  }, [reach, sort]);

  const filterKey = [reach, sort, radius, includeNsfw, (languages ?? []).join(',')].join('|');

  const load = useCallback(async () => {
    setLoading(true);
    setError(null);
    try {
      const page = await api.getDeck({ reach, sort, radiusKm: radius, includeNsfw, languages });
      setPosts(page.rows);
      setCursorState({ key: filterKey, cursor: page.nextCursor });
    } catch {
      setError(t('deck.errorLoad'));
      setPosts([]);
      setCursorState({ key: filterKey, cursor: null });
    } finally {
      setLoading(false);
    }
  }, [reach, sort, radius, includeNsfw, languages, filterKey, t]);

  const loadMore = useCallback(async () => {
    if (cursorState.key !== filterKey || !cursorState.cursor) return;
    setLoadingMore(true);
    try {
      const page = await api.getDeck({
        reach,
        sort,
        radiusKm: radius,
        includeNsfw,
        languages,
        cursor: cursorState.cursor,
      });
      setPosts((prev) => {
        const seen = new Set(prev.map((p) => p.post_id));
        return [...prev, ...page.rows.filter((p) => !seen.has(p.post_id))];
      });
      setCursorState({ key: filterKey, cursor: page.nextCursor });
    } catch {
      setError(t('deck.errorMore'));
    } finally {
      setLoadingMore(false);
    }
  }, [cursorState, filterKey, reach, sort, radius, includeNsfw, languages, t]);

  useEffect(() => {
    const timer = setTimeout(() => void load(), 250);
    return () => clearTimeout(timer);
  }, [load]);

  async function decide(post: PostCard, direction: SwipeDirection) {
    if (busy) return;
    setBusy(true);
    try {
      await api.swipePost(post.post_id, direction);
      if (direction === 'interested') {
        setToast(t('deck.toastInterested'));
        setUndoPost(null);
      } else {
        setToast(t('deck.toastSkipped'));
        setUndoPost(post);
      }
    } catch {
      setToast(t('deck.toastUnavailable'));
      setUndoPost(null);
    } finally {
      setPosts((prev) => prev.filter((p) => p.post_id !== post.post_id));
      setBusy(false);
      setActivityAt(Date.now());
    }
  }

  /** Put a skipped post back at the front of the deck and delete the swipe. */
  async function undoSkip(post: PostCard) {
    setToast(null);
    setUndoPost(null);
    try {
      await api.undoSwipe(post.post_id);
      setPosts((prev) => (prev.some((p) => p.post_id === post.post_id) ? prev : [post, ...prev]));
      setActivityAt(Date.now());
    } catch {
      setToast(t('deck.toastUndoError'));
    }
  }

  const top = posts[0];

  // Card-based coach: after a stretch of inactivity, hint the swipe gesture.
  useEffect(() => {
    if (view !== 'cards' || !top || helpOpen) return;
    const timer = setTimeout(() => setHelpOpen(true), SWIPE_HELP_IDLE_MS);
    return () => clearTimeout(timer);
  }, [view, top, helpOpen, activityAt]);

  function closeHelp() {
    setHelpOpen(false);
    setActivityAt(Date.now());
  }

  // Toasts self-dismiss; the undo offer lingers a little longer.
  useEffect(() => {
    if (!toast) return;
    const timer = setTimeout(() => {
      setToast(null);
      setUndoPost(null);
    }, undoPost ? 6000 : 4000);
    return () => clearTimeout(timer);
  }, [toast, undoPost]);

  // Cards: keep a small queue ahead of the user as they swipe.
  useEffect(() => {
    if (view !== 'cards' || loading || loadingMore) return;
    if (cursorState.key !== filterKey || cursorState.cursor === null) return;
    if (posts.length > 3) return;
    void loadMore();
  }, [view, loading, loadingMore, cursorState, filterKey, posts.length, loadMore]);

  return (
    <div>
      <div className="space-y-2.5 border-b border-slate-200 bg-slate-50 px-4 py-3">
        <div className="flex items-center justify-between gap-2">
          <Segmented
            value={reach}
            onChange={setReach}
            options={[
              { value: 'near', label: t('deck.near') },
              { value: 'remote', label: t('deck.remote') },
              { value: 'all', label: t('deck.all') },
            ]}
          />
          <Segmented
            value={view}
            onChange={setView}
            options={[
              { value: 'cards', label: t('deck.cards') },
              { value: 'list', label: t('deck.list') },
            ]}
          />
        </div>

        <div className="flex items-center gap-2">
          <span className="w-14 text-xs text-slate-500">{t('deck.distance')}</span>
          <input
            type="range"
            min={RADIUS_MIN}
            max={RADIUS_MAX}
            value={radius}
            disabled={reach === 'remote'}
            onChange={(e) => setRadius(Number(e.target.value))}
            className="flex-1 accent-teal-700"
          />
          <span className="rounded-full bg-slate-100 px-2 py-0.5 text-[11px] font-bold text-slate-600">{t('deck.radius', { radius })}</span>
          <Segmented
            value={sort}
            onChange={setSort}
            options={[
              { value: 'recent', label: t('deck.recent') },
              { value: 'nearest', label: t('deck.nearest'), disabled: !isNearestValid(reach) },
            ]}
          />
        </div>

        <div className="flex items-center gap-2">
          <div className="flex-1">
            <LanguagePicker value={languages} onChange={setLanguages} />
          </div>
          <Toggle checked={includeNsfw} onChange={setIncludeNsfw} label={t('deck.showNsfw')} />
        </div>
      </div>

      {error && <div className="p-4"><Banner kind="error">{error}</Banner></div>}
      {loading && posts.length === 0 && <Splash label={t('deck.loading')} />}

      {!loading && posts.length === 0 && !error && (
        <EmptyState
          title={t('deck.emptyTitle')}
          hint={t('deck.emptyHint')}
        />
      )}

      {view === 'list' && posts.length > 0 && (
        <>
          <PostList
            posts={posts}
            onInterested={(p) => void decide(p, 'interested')}
            onSkip={(p) => void decide(p, 'skipped')}
            onReport={(p) => setReportTarget({ kind: 'post', postId: p.post_id, nsfw: p.nsfw })}
          />
          <LoadMore
            hasMore={cursorState.key === filterKey && cursorState.cursor !== null}
            loading={loadingMore}
            onClick={() => void loadMore()}
          />
        </>
      )}

      {view === 'cards' && top && (
        <>
          <div className="relative h-[470px] overflow-x-clip">
            {posts[1] && (
              <div className="pointer-events-none absolute inset-x-6 top-6 h-[430px] rounded-2xl border border-slate-200 bg-white opacity-60" />
            )}
            <SwipeCard key={top.post_id} post={top} onDecide={(d) => void decide(top, d)} disabled={busy} />
            <SwipeHelpOverlay open={helpOpen} onClose={closeHelp} />
          </div>
          <div className="flex justify-center gap-3 pt-2">
            <button
              type="button"
              aria-label={t('deck.skip')}
              disabled={busy}
              onClick={() => void decide(top, 'skipped')}
              className="flex h-16 w-16 items-center justify-center rounded-full border border-slate-200 bg-white text-2xl text-red-700 shadow-sm disabled:opacity-50"
            >
              ✕
            </button>
            <button
              type="button"
              aria-label={t('deck.interested')}
              disabled={busy}
              onClick={() => void decide(top, 'interested')}
              className="flex h-16 w-16 items-center justify-center rounded-full border border-slate-200 bg-white text-2xl text-teal-700 shadow-sm disabled:opacity-50"
            >
              ♥
            </button>
          </div>
          <div className="pt-2 text-center">
            <button
              type="button"
              className="text-[12px] font-semibold text-slate-400 hover:text-teal-700"
              onClick={() => setReportTarget({ kind: 'post', postId: top.post_id, nsfw: top.nsfw })}
            >
              {t('report.action')}
            </button>
          </div>
        </>
      )}

      {toast && (
        <div className="pointer-events-none fixed bottom-20 left-1/2 z-30 flex -translate-x-1/2 items-center gap-3 rounded-xl bg-slate-900 px-3.5 py-2.5 text-[13px] text-white shadow-lg">
          <span>{toast}</span>
          {undoPost && (
            <button
              type="button"
              onClick={() => void undoSkip(undoPost)}
              className="pointer-events-auto rounded-lg bg-white/15 px-2.5 py-1 font-bold text-teal-300 hover:bg-white/25"
            >
              {t('deck.undo')}
            </button>
          )}
        </div>
      )}

      <ReportSheet
        open={reportTarget !== null}
        target={reportTarget}
        onClose={() => setReportTarget(null)}
        onReported={() => {
          setUndoPost(null);
          setToast(t('report.success'));
        }}
      />
    </div>
  );
}
