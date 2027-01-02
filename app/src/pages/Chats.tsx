import { useCallback, useEffect, useRef, useState } from 'react';
import { useTranslation } from 'react-i18next';
import { Link, useNavigate, useSearchParams } from 'react-router-dom';
import { api } from '../lib/api';
import { useAuth } from '../app/AuthProvider';
import type { ThreadSummary } from '../lib/types';
import { chatsUserPath } from '../lib/domain/chats';
import { relativeTime } from '../lib/domain/posts';
import { Banner, Button, EmptyState, LoadMore, Segmented, Sheet, Splash } from '../components/ui';

type ChatFilter = 'all' | 'author' | 'responder';

/** The slice of a `messages` row AppLayout forwards with the realtime ping. */
type MessageRow = { thread_id?: string; sender_id?: string; body?: string; created_at?: string };

const EMPTY_COPY: Record<ChatFilter, { titleKey: string; hintKey: string }> = {
  all: { titleKey: 'chats.emptyAllTitle', hintKey: 'chats.emptyAllHint' },
  author: { titleKey: 'chats.emptyAuthorTitle', hintKey: 'chats.emptyAuthorHint' },
  responder: { titleKey: 'chats.emptyResponderTitle', hintKey: 'chats.emptyResponderHint' },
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
  const { t, i18n } = useTranslation();
  const navigate = useNavigate();
  const { user } = useAuth();
  const [searchParams, setSearchParams] = useSearchParams();
  const postFilter = searchParams.get('post');
  const userFilter = searchParams.get('user');
  const userHandle = searchParams.get('handle');
  const [threads, setThreads] = useState<ThreadSummary[]>([]);
  const [nextCursor, setNextCursor] = useState<string | null>(null);
  const [filter, setFilter] = useState<ChatFilter>('all');
  const [loading, setLoading] = useState(true);
  const [loadingMore, setLoadingMore] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [filterBlocked, setFilterBlocked] = useState(false);
  const [confirmAction, setConfirmAction] = useState<'block' | 'unblock' | null>(null);
  const [confirmBusy, setConfirmBusy] = useState(false);
  const [confirmError, setConfirmError] = useState<string | null>(null);

  const loadFilterBlock = useCallback(async () => {
    if (!userFilter) {
      setFilterBlocked(false);
      return;
    }
    try {
      const blocks = await api.getMyBlocks();
      setFilterBlocked(blocks.some((block) => block.target_id === userFilter));
    } catch {
      // Leave CTA state unchanged; chat list still loads.
    }
  }, [userFilter]);

  const load = useCallback(async () => {
    setLoading(true);
    try {
      const page = await api.getMyThreads({
        role: filter === 'all' ? null : filter,
        postId: postFilter,
        userId: userFilter,
      });
      setThreads(page.rows);
      setNextCursor(page.nextCursor);
      setError(null);
    } catch {
      setError(t('chats.errorLoad'));
      setThreads([]);
      setNextCursor(null);
    } finally {
      setLoading(false);
    }
  }, [filter, postFilter, userFilter, t]);

  // Background refresh. A plain refetch would replace the list with page 1 and
  // throw away everything the user scrolled to, so merge instead: the newest
  // page is authoritative for the threads it contains, older pages are kept,
  // and the cursor is left alone so `Load more` still walks backwards from
  // where the user actually is.
  const refresh = useCallback(async () => {
    try {
      const page = await api.getMyThreads({
        role: filter === 'all' ? null : filter,
        postId: postFilter,
        userId: userFilter,
      });
      setThreads((prev) => mergeThreads(prev, page.rows));
      setNextCursor((cur) => cur ?? page.nextCursor);
      setError(null);
    } catch {
      // A background refresh must never wipe an already-good list.
    }
  }, [filter, postFilter, userFilter]);

  const loadMore = useCallback(async () => {
    if (!nextCursor) return;
    setLoadingMore(true);
    try {
      const page = await api.getMyThreads({
        cursor: nextCursor,
        role: filter === 'all' ? null : filter,
        postId: postFilter,
        userId: userFilter,
      });
      setThreads((prev) => {
        const seen = new Set(prev.map((t) => t.thread_id));
        return [...prev, ...page.rows.filter((t) => !seen.has(t.thread_id))];
      });
      setNextCursor(page.nextCursor);
    } catch {
      setError(t('chats.errorMore'));
    } finally {
      setLoadingMore(false);
    }
  }, [nextCursor, filter, postFilter, userFilter, t]);

  function clearChatFilter() {
    setSearchParams({}, { replace: true });
  }

  async function confirmUserBlock() {
    if (!userFilter || !confirmAction) return;
    setConfirmBusy(true);
    setConfirmError(null);
    try {
      if (confirmAction === 'block') await api.blockUser(userFilter);
      else await api.unblockUser(userFilter);
      setConfirmAction(null);
      await loadFilterBlock();
      await load();
    } catch {
      setConfirmError(t(confirmAction === 'block' ? 'chats.blockError' : 'chats.unblockError'));
    } finally {
      setConfirmBusy(false);
    }
  }

  useEffect(() => {
    void load();
  }, [load]);

  useEffect(() => {
    void loadFilterBlock();
  }, [loadFilterBlock]);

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
      <h2 className="mb-3 text-xs font-bold uppercase tracking-wider text-slate-500">{t('chats.title')}</h2>

      {(postFilter || userFilter) && (
        <div className="mb-3 flex items-center justify-between gap-2 rounded-xl border border-teal-200 bg-teal-50 px-3 py-2 text-[13px] text-teal-900">
          <span className="font-semibold">
            {userFilter
              ? userHandle
                ? t('chats.filteredUser', { handle: userHandle })
                : t('chats.filteredUserFallback')
              : t('chats.filteredPost')}
          </span>
          <div className="flex shrink-0 items-center gap-1">
            {userFilter && userFilter !== user?.id && (
              <Button
                size="sm"
                variant="ghost"
                onClick={() => {
                  setConfirmError(null);
                  setConfirmAction(filterBlocked ? 'unblock' : 'block');
                }}
              >
                {filterBlocked ? t('chats.unblock') : t('chats.block')}
              </Button>
            )}
            <Button size="sm" variant="ghost" onClick={clearChatFilter}>
              {t('chats.clearFilter')}
            </Button>
          </div>
        </div>
      )}

      <Segmented
        value={filter}
        onChange={setFilter}
        className="mb-4"
        options={[
          { value: 'all', label: t('chats.filterAll') },
          { value: 'author', label: t('chats.filterAuthor') },
          { value: 'responder', label: t('chats.filterResponder') },
        ]}
      />

      {error && <div className="mb-3"><Banner kind="error" onClose={() => setError(null)}>{error}</Banner></div>}

      {loading ? (
        <Splash label={t('chats.loading')} />
      ) : threads.length === 0 ? (
        postFilter || userFilter ? (
          <EmptyState title={t('chats.emptyFiltered')} />
        ) : (
          <EmptyState title={t(EMPTY_COPY[filter].titleKey)} hint={t(EMPTY_COPY[filter].hintKey)} />
        )
      ) : (
        <>
          <ul className="space-y-3">
            {threads.map((thread) => (
              <li key={thread.thread_id}>
                <div
                  role="button"
                  tabIndex={0}
                  onClick={() => navigate(`/chats/${thread.thread_id}`)}
                  onKeyDown={(e) => {
                    if (e.target === e.currentTarget && (e.key === 'Enter' || e.key === ' ')) {
                      e.preventDefault();
                      navigate(`/chats/${thread.thread_id}`);
                    }
                  }}
                  className={`w-full cursor-pointer rounded-2xl border p-4 text-left ${
                    thread.unread ? 'border-teal-200 bg-teal-50/60' : 'border-slate-200 bg-white'
                  }`}
                >
                  <div className="mb-1 flex items-center justify-between gap-2">
                    <span className="flex items-center gap-1.5">
                      {thread.unread && (
                        <span className="h-2 w-2 shrink-0 rounded-full bg-teal-600" aria-label={t('chats.unread')} />
                      )}
                      {thread.kind === 'group' ? (
                        <>
                          <span className="font-bold">{t('chats.group')}</span>
                          <span className="rounded-full bg-slate-100 px-2 py-0.5 text-[10px] font-bold text-slate-500">
                            {t('chats.groupMembers', { count: thread.member_count })}
                          </span>
                        </>
                      ) : thread.other_handle && thread.other_user_id ? (
                        <Link
                          to={chatsUserPath(thread.other_user_id, thread.other_handle)}
                          onClick={(e) => e.stopPropagation()}
                          className="font-bold text-teal-700 hover:underline"
                        >
                          {thread.other_blocked
                            ? t('chats.blockedHandle', { handle: thread.other_handle })
                            : `@${thread.other_handle}`}
                        </Link>
                      ) : thread.other_handle ? (
                        <span className="font-bold">
                          {thread.other_blocked
                            ? t('chats.blockedHandle', { handle: thread.other_handle })
                            : `@${thread.other_handle}`}
                        </span>
                      ) : (
                        <span className="font-bold text-slate-400">{t('chats.anonymous')}</span>
                      )}
                      {thread.kind !== 'group' && (
                        <span
                          className={`rounded-full px-2 py-0.5 text-[10px] font-bold uppercase tracking-wide ${
                            thread.my_role === 'author'
                              ? 'bg-teal-50 text-teal-700'
                              : 'bg-slate-100 text-slate-500'
                          }`}
                        >
                          {thread.my_role === 'author' ? t('chats.yourPost') : t('chats.youReplied')}
                        </span>
                      )}
                      {thread.my_status === 'left' && (
                        <span className="rounded-full bg-amber-50 px-2 py-0.5 text-[10px] font-bold uppercase tracking-wide text-amber-700">
                          {t('chats.leftBadge')}
                        </span>
                      )}
                      {thread.my_status === 'active' && thread.chat_closed && (
                        <span className="rounded-full bg-slate-100 px-2 py-0.5 text-[10px] font-bold uppercase tracking-wide text-slate-500">
                          {t('chats.closedBadge')}
                        </span>
                      )}
                    </span>
                    {thread.last_at && <span className="shrink-0 text-[12px] text-slate-400">{relativeTime(thread.last_at, Date.now(), i18n.language)}</span>}
                  </div>
                  <p className={`truncate text-[13px] ${thread.unread ? 'font-semibold text-slate-700' : 'text-slate-500'}`}>
                    {thread.last_message_moderation_hidden
                      ? t('chats.messageRemoved')
                      : thread.last_body ?? t('chats.sayHello')}
                  </p>
                  {thread.post_unavailable ? (
                    <p className="mt-0.5 truncate text-[12px] text-slate-400">{t('chats.postUnavailable')}</p>
                  ) : (
                    thread.post_excerpt && (
                      <p className="mt-0.5 truncate text-[12px] text-slate-400" title={thread.post_excerpt}>
                        <span className="text-slate-400/80">{t('chats.postPrefix')}</span>
                        {thread.post_excerpt}
                      </p>
                    )
                  )}
                </div>
              </li>
            ))}
          </ul>
          <LoadMore hasMore={nextCursor !== null} loading={loadingMore} onClick={() => void loadMore()} />
        </>
      )}

      <Sheet
        open={confirmAction !== null}
        onClose={() => {
          if (confirmBusy) return;
          setConfirmAction(null);
          setConfirmError(null);
        }}
      >
        <h3 className="mb-1 text-base font-bold">
          {confirmAction
            ? t(confirmAction === 'block' ? 'chats.blockTitle' : 'chats.unblockTitle', {
                handle: userHandle ?? '',
              })
            : ''}
        </h3>
        <p className="mb-4 text-sm leading-relaxed text-slate-600">
          {confirmAction
            ? t(confirmAction === 'block' ? 'chats.blockBody' : 'chats.unblockBody', {
                handle: userHandle ?? '',
              })
            : ''}
        </p>
        {confirmError && (
          <div className="mb-3">
            <Banner kind="error" onClose={() => setConfirmError(null)}>
              {confirmError}
            </Banner>
          </div>
        )}
        <div className="flex flex-col gap-2">
          <Button
            variant={confirmAction === 'block' ? 'danger' : 'primary'}
            className="w-full"
            disabled={confirmBusy}
            onClick={() => void confirmUserBlock()}
          >
            {confirmAction === 'block' ? t('chats.block') : t('chats.unblock')}
          </Button>
          <Button
            variant="ghost"
            className="w-full"
            disabled={confirmBusy}
            onClick={() => {
              setConfirmAction(null);
              setConfirmError(null);
            }}
          >
            {t('common.cancel')}
          </Button>
        </div>
      </Sheet>
    </div>
  );
}
