import { useCallback, useEffect, useState } from 'react';
import { useNavigate } from 'react-router-dom';
import { api } from '../lib/api';
import type { MyPost } from '../lib/types';
import { expiryLabel } from '../lib/domain/posts';
import { labelForLanguage } from '../lib/domain/languages';
import { Banner, Button, EmptyState, Splash } from '../components/ui';

export default function MyPosts() {
  const navigate = useNavigate();
  const [posts, setPosts] = useState<MyPost[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [busyId, setBusyId] = useState<string | null>(null);

  const load = useCallback(async () => {
    setLoading(true);
    try {
      setPosts(await api.getMyPosts());
      setError(null);
    } catch {
      setError('Could not load your posts.');
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => {
    void load();
  }, [load]);

  async function close(postId: string) {
    setBusyId(postId);
    try {
      await api.closePost(postId);
      setPosts((prev) => prev.map((p) => (p.id === postId ? { ...p, status: 'closed' } : p)));
    } catch {
      setError('Could not close that post.');
    } finally {
      setBusyId(null);
    }
  }

  if (loading) return <Splash label="Loading your posts…" />;

  return (
    <div className="p-4">
      <div className="mb-4 flex items-center justify-between">
        <h2 className="text-xs font-bold uppercase tracking-wider text-slate-500">My posts</h2>
        <button type="button" className="text-sm font-semibold text-teal-700" onClick={() => navigate('/post')}>
          New post ›
        </button>
      </div>

      {error && <div className="mb-3"><Banner kind="error" onClose={() => setError(null)}>{error}</Banner></div>}

      {posts.length === 0 ? (
        <EmptyState title="You haven't posted yet." hint="Tap the + button to add a note." />
      ) : (
        <ul className="space-y-3">
          {posts.map((post) => (
            <li key={post.id} className="rounded-2xl border border-slate-200 bg-white p-4">
              <p className="mb-2 break-words text-[15px] font-semibold leading-snug">{post.text}</p>
              <div className="flex flex-wrap items-center gap-1.5 text-[11px] font-bold">
                <span className="rounded-full bg-slate-100 px-2 py-0.5 text-slate-600">
                  {post.is_remote ? 'remote' : (post.area_label ?? 'local')}
                </span>
                <span className="rounded-full bg-blue-50 px-2 py-0.5 text-blue-700">{labelForLanguage(post.lang)}</span>
                {post.nsfw && <span className="rounded-full bg-red-50 px-2 py-0.5 text-red-700">NSFW</span>}
                <span className="rounded-full bg-slate-100 px-2 py-0.5 text-slate-600">
                  {post.status} · {post.status === 'open' ? expiryLabel(post.expires_at) : post.status}
                </span>
              </div>
              <div className="mt-3 flex items-center gap-4">
                <div>
                  <div className="text-xl font-extrabold">{post.interested_count}</div>
                  <div className="text-[11px] text-slate-500">interested</div>
                </div>
                <div className="flex-1" />
                {post.status === 'open' && (
                  <Button size="sm" variant="ghost" disabled={busyId === post.id} onClick={() => void close(post.id)}>
                    Close post
                  </Button>
                )}
              </div>
            </li>
          ))}
        </ul>
      )}
    </div>
  );
}
