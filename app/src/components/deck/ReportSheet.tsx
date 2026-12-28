import { useState } from 'react';
import { api } from '../../lib/api';
import type { PostCard } from '../../lib/types';
import { Banner, Button, Sheet } from '../ui';

const REASONS = ['Untagged NSFW', 'Spam', 'Unsafe / abusive', 'Other'];

export function ReportSheet({
  post,
  onClose,
  onDone,
}: {
  post: PostCard | null;
  onClose: () => void;
  onDone: (message: string) => void;
}) {
  const [reason, setReason] = useState(REASONS[0]);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  async function run(action: 'report' | 'block') {
    if (!post) return;
    setBusy(true);
    setError(null);
    try {
      if (action === 'report') {
        await api.reportPost(post.post_id, reason);
        onDone('Reported — thanks. Three reports hide a post.');
      } else {
        await api.blockAuthor(post.post_id);
        onDone('Blocked — their posts are hidden.');
      }
      onClose();
    } catch {
      setError('Something went wrong. Try again.');
    } finally {
      setBusy(false);
    }
  }

  return (
    <Sheet open={!!post} onClose={onClose}>
      <h3 className="mb-1 text-base font-bold">Report or block</h3>
      <p className="mb-3 text-xs text-slate-500">Untagged NSFW or abuse? Reporting helps.</p>
      <div className="mb-3 flex flex-wrap gap-2">
        {REASONS.map((r) => (
          <button
            key={r}
            type="button"
            onClick={() => setReason(r)}
            className={`rounded-full border px-3 py-1.5 text-[13px] font-semibold ${
              reason === r ? 'border-teal-700 bg-teal-700 text-white' : 'border-slate-200 bg-white text-slate-700'
            }`}
          >
            {r}
          </button>
        ))}
      </div>
      {error && <div className="mb-3"><Banner kind="error">{error}</Banner></div>}
      <div className="flex flex-wrap gap-2">
        <Button size="sm" disabled={busy} onClick={() => void run('report')}>
          Report post
        </Button>
        <Button size="sm" variant="ghost" disabled={busy} onClick={() => void run('block')}>
          Block this person
        </Button>
        <Button size="sm" variant="ghost" onClick={onClose}>
          Cancel
        </Button>
      </div>
    </Sheet>
  );
}
