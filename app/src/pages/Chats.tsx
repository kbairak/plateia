import { useCallback, useEffect, useRef, useState } from 'react';
import { useNavigate } from 'react-router-dom';
import { api } from '../lib/api';
import { useAuth } from '../app/AuthProvider';
import type { ThreadSummary } from '../lib/types';
import { relativeTime } from '../lib/domain/posts';
import { Banner, EmptyState, LoadMore, Segmented, Splash } from '../components/ui';

type ChatFilter = 'all' | 'author' | 'responder';

/** The slice of a `messages` row AppLayout forwards with the realtime ping. */
type MessageRow = { thread_id?: string; sender_id?: string; body?: string; created_at?: string };

const EMPTY_COPY: Record<ChatFilter, { title: string; hint: string }> = {
  all: { title: 'No conversations yet.', hint: 'Start one from your Interested list.' },
  author: { title: 'No one has messaged your posts yet.', hint: 'Chats from posts you wrote will land here.' },
  responder: { title: "You haven't started any chats yet.", hint: 'Tap "Start chat" on a post in Interested.' },
};

/** Newest first, tie-broken by id — the same order the RPC returns. */
function byRecency(a: ThreadSummary, b: ThreadSummary): number {
  return (b.last_at ?? '').localeCompare(a.last_at ?? '') || a.thread_id.localeCompare(b.thread_id);
}

/**
 * Overlay `incoming` onto `prev` by thread id and re-sort. Used for background
 * refreshes so a new message can't discard pages the user already scrolled to.
 */
function mergeThreads(prev: ThreadSummary[], incoming: ThreadSummary[]): ThreadSummary[] {
  const byId = new Map(prev.map((t) => [t.thread_id, t]));
  for (const t of incoming) byId.set(t.thread_id, t);
  return [...byId.values()].sort(byRecency);
}

export default function Chats() {
  const navigate = useNavigate();
  const { user } = useAuth();
  const [threads, setThreads] = useState<ThreadSummary[]>([]);
  const [nextCursor, setNextCursor] = useState<string | null>(null);
  const [filter, setFilter] = useState<ChatFilter>('all');
  const [loading, setLoading] = useState(true);
  const [loadingMore, setLoadingMore] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const load = useCallback(async () => {
    setLoading(true);
    try {
      const page = await api.getMyThreads({ role: filter === 'all' ? null : filter });
      setThreads(page.rows);
      setNextCursor(page.nextCursor);
      setError(null);
    } catch {
      setError('Could not load your chats.');
      setThreads([]);
      setNextCursor(null);
    } finally {
      setLoading(false);
    }
  }, [filter]);

  // Background refresh. A plain refetch would replace the list with page 1 and
  // throw away everything the user scrolled to, so merge instead: the newest
  // page is authoritative for the threads it contains, older pages are kept,
  // and the cursor is left alone so `Load more` still walks backwards from
  // where the user actually is.
  const refresh = useCallback(async () => {
    try {
      const page = await api.getMyThreads({ role: filter === 'all' ? null : filter });
      setThreads((prev) => mergeThreads(prev, page.rows));
      setNextCursor((cur) => cur ?? page.nextCursor);
      setError(null);
    } catch {
      // A background refresh must never wipe an already-good list.
    }
  }, [filter]);

  const loadMore = useCallback(async () => {
    if (!nextCursor) return;
    setLoadingMore(true);
    try {
      const page = await api.getMyThreads({ cursor: nextCursor, role: filter === 'all' ? null : filter });
      setThreads((prev) => {
        const seen = new Set(prev.map((t) => t.thread_id));
        return [...prev, ...page.rows.filter((t) => !seen.has(t.thread_id))];
      });
      setNextCursor(page.nextCursor);
    } catch {
      setError('Could not load more chats.');
    } finally {
      setLoadingMore(false);
    }
  }, [nextCursor, filter]);

  useEffect(() => {
    void load();
  }, [load]);

  // Live list. Realtime is owned by AppLayout (it also drives the nav badge): it
  // forwards the changed `messages` row with the event, so a row we already hold
  // can be updated — and re-ordered — immediately, without waiting for a fetch.
  // The debounced merge refresh then covers threads we don't have yet (a brand
  // new chat, or one past the pages we've loaded).
  const refreshRef = useRef(refresh);
  useEffect(() => {
    refreshRef.current = refresh;
  }, [refresh]);

  const applyMessage = useCallback(
    (row: MessageRow) => {
      if (!row.thread_id) return;
      setThreads((prev) => {
        const index = prev.findIndex((t) => t.thread_id === row.thread_id);
        // Not loaded, or filtered out by the active tab — the refresh handles it.
        if (index === -1) return prev;
        const next = [...prev];
        next[index] = {
          ...next[index],
          last_body: row.body ?? next[index].last_body,
          last_at: row.created_at ?? next[index].last_at,
          unread: row.sender_id !== user?.id,
        };
        return next.sort(byRecency);
      });
    },
    [user?.id],
  );

  useEffect(() => {
    let timer: ReturnType<typeof setTimeout> | undefined;
    const onChatsChanged = (event: Event) => {
      const detail = (event as CustomEvent<MessageRow | undefined>).detail;
      if (detail) applyMessage(detail);
      clearTimeout(timer);
      timer = setTimeout(() => void refreshRef.current(), 400);
    };
    window.addEventListener('plateia:chats', onChatsChanged);
    return () => {
      clearTimeout(timer);
      window.removeEventListener('plateia:chats', onChatsChanged);
    };
  }, [applyMessage]);

  return (
    <div className="p-4">
      <h2 className="mb-3 text-xs font-bold uppercase tracking-wider text-slate-500">Chats</h2>

      <Segmented
        value={filter}
        onChange={setFilter}
        className="mb-4"
        options={[
          { value: 'all', label: 'All' },
          { value: 'author', label: 'My posts' },
          { value: 'responder', label: 'Responded' },
        ]}
      />

      {error && <div className="mb-3"><Banner kind="error" onClose={() => setError(null)}>{error}</Banner></div>}

      {loading ? (
        <Splash label="Loading chats…" />
      ) : threads.length === 0 ? (
        <EmptyState title={EMPTY_COPY[filter].title} hint={EMPTY_COPY[filter].hint} />
      ) : (
        <>
          <ul className="space-y-3">
            {threads.map((thread) => (
              <li key={thread.thread_id}>
                <button
                  type="button"
                  onClick={() => navigate(`/chats/${thread.thread_id}`)}
                  className={`w-full rounded-2xl border p-4 text-left ${
                    thread.unread ? 'border-teal-200 bg-teal-50/60' : 'border-slate-200 bg-white'
                  }`}
                >
                  <div className="mb-1 flex items-center justify-between gap-2">
                    <span className="flex items-center gap-1.5">
                      {thread.unread && (
                        <span className="h-2 w-2 shrink-0 rounded-full bg-teal-600" aria-label="Unread" />
                      )}
                      {thread.other_handle ? (
                        <span className="font-bold">@{thread.other_handle}</span>
                      ) : (
                        <span className="font-bold text-slate-400">Anonymous</span>
                      )}
                      <span
                        className={`rounded-full px-2 py-0.5 text-[10px] font-bold uppercase tracking-wide ${
                          thread.my_role === 'author'
                            ? 'bg-teal-50 text-teal-700'
                            : 'bg-slate-100 text-slate-500'
                        }`}
                      >
                        {thread.my_role === 'author' ? 'Your post' : 'You replied'}
                      </span>
                    </span>
                    {thread.last_at && <span className="shrink-0 text-[12px] text-slate-400">{relativeTime(thread.last_at)}</span>}
                  </div>
                  <p className={`truncate text-[13px] ${thread.unread ? 'font-semibold text-slate-700' : 'text-slate-500'}`}>
                    {thread.last_body ?? 'Say hello'}
                  </p>
                  {thread.post_excerpt && (
                    <p className="mt-0.5 truncate text-[12px] text-slate-400" title={thread.post_excerpt}>
                      <span className="text-slate-400/80">Post: </span>
                      {thread.post_excerpt}
                    </p>
                  )}
                  {thread.blocked && <p className="mt-1 text-[12px] font-semibold text-red-600">Blocked</p>}
                </button>
              </li>
            ))}
          </ul>
          <LoadMore hasMore={nextCursor !== null} loading={loadingMore} onClick={() => void loadMore()} />
        </>
      )}
    </div>
  );
}
