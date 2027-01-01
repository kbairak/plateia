import { useCallback, useEffect, useState } from 'react';
import { useTranslation } from 'react-i18next';
import { useNavigate } from 'react-router-dom';
import { api } from '../lib/api';
import type { ShortlistCard } from '../lib/types';
import { PostMeta } from '../components/deck/PostMeta';
import { Banner, Button, EmptyState, LoadMore, Splash } from '../components/ui';
import { ReportSheet, type ReportTarget } from '../components/ReportSheet';

export default function Interested() {
  const { t } = useTranslation();
  const navigate = useNavigate();
  const [rows, setRows] = useState<ShortlistCard[]>([]);
  const [nextCursor, setNextCursor] = useState<string | null>(null);
  const [loading, setLoading] = useState(true);
  const [loadingMore, setLoadingMore] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [busyId, setBusyId] = useState<string | null>(null);
  const [reportTarget, setReportTarget] = useState<ReportTarget | null>(null);
  const [notice, setNotice] = useState<string | null>(null);

  const load = useCallback(async () => {
    setLoading(true);
    try {
      const page = await api.getInterested();
      setRows(page.rows);
      setNextCursor(page.nextCursor);
      setError(null);
    } catch {
      setError(t('interested.errorLoad'));
      setRows([]);
      setNextCursor(null);
    } finally {
      setLoading(false);
    }
  }, [t]);

  const loadMore = useCallback(async () => {
    if (!nextCursor) return;
    setLoadingMore(true);
    try {
      const page = await api.getInterested({ cursor: nextCursor });
      setRows((prev) => {
        const seen = new Set(prev.map((p) => p.post_id));
        return [...prev, ...page.rows.filter((p) => !seen.has(p.post_id))];
      });
      setNextCursor(page.nextCursor);
    } catch {
      setError(t('interested.errorMore'));
    } finally {
      setLoadingMore(false);
    }
  }, [nextCursor, t]);

  useEffect(() => {
    void load();
  }, [load]);

  async function discard(postId: string) {
    setBusyId(postId);
    try {
      await api.discardInterested(postId);
      setRows((prev) => prev.filter((p) => p.post_id !== postId));
    } catch {
      setError(t('interested.errorDiscard'));
    } finally {
      setBusyId(null);
    }
  }

  async function openChat(post: ShortlistCard) {
    // A thread already exists — go straight to it rather than round-tripping.
    if (post.thread_id) {
      navigate(`/chats/${post.thread_id}`);
      return;
    }
    setBusyId(post.post_id);
    try {
      const threadId = await api.startChat(post.post_id);
      navigate(`/chats/${threadId}`);
    } catch {
      setError(t('interested.errorUnavailable'));
    } finally {
      setBusyId(null);
    }
  }

  if (loading) return <Splash label={t('interested.loading')} />;

  return (
    <div className="p-4">
      <h2 className="mb-1 text-xs font-bold uppercase tracking-wider text-slate-500">
        {t('interested.heading', { count: rows.length, more: nextCursor ? '+' : '' })}
      </h2>
      <p className="mb-4 text-sm text-slate-500">{t('interested.subtitle')}</p>

      {error && <div className="mb-3"><Banner kind="error" onClose={() => setError(null)}>{error}</Banner></div>}
      {notice && <div className="mb-3"><Banner kind="info" onClose={() => setNotice(null)}>{notice}</Banner></div>}

      {rows.length === 0 ? (
        <EmptyState
          title={t('interested.emptyTitle')}
          hint={t('interested.emptyHint')}
        />
      ) : (
        <>
          <ul className="space-y-3">
            {rows.map((post) => (
              <li key={post.post_id} className="rounded-2xl border border-slate-200 bg-white p-4">
                <p className="mb-3 break-words text-[16px] font-semibold leading-snug">{post.post_text}</p>
                <div className="mb-3 flex items-center justify-between">
                  <PostMeta post={post} />
                  <span className="text-[12px] text-slate-400">{t('postList.anonymous')}</span>
                </div>
                <div className="flex gap-2">
                  <Button size="sm" disabled={busyId === post.post_id} onClick={() => void openChat(post)}>
                    {post.thread_id ? t('interested.goToChat') : t('interested.startChat')}
                  </Button>
                  <Button
                    size="sm"
                    variant="ghost"
                    disabled={busyId === post.post_id}
                    onClick={() => void discard(post.post_id)}
                  >
                    {t('interested.discard')}
                  </Button>
                  <button
                    type="button"
                    className="ml-auto text-[12px] font-semibold text-slate-400 hover:text-teal-700"
                    onClick={() => setReportTarget({ kind: 'post', postId: post.post_id, nsfw: post.nsfw })}
                  >
                    {t('report.action')}
                  </button>
                </div>
              </li>
            ))}
          </ul>
          <LoadMore hasMore={nextCursor !== null} loading={loadingMore} onClick={() => void loadMore()} />
        </>
      )}

      <ReportSheet
        open={reportTarget !== null}
        target={reportTarget}
        onClose={() => setReportTarget(null)}
        onReported={() => setNotice(t('report.success'))}
      />
    </div>
  );
}
