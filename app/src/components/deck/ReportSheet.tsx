import { useState } from 'react';
import { useTranslation } from 'react-i18next';
import { api } from '../../lib/api';
import type { PostCard } from '../../lib/types';
import { Banner, Button, Sheet } from '../ui';

const REASONS = [
  { value: 'Untagged NSFW', labelKey: 'report.reasonUntaggedNsfw' },
  { value: 'Spam', labelKey: 'report.reasonSpam' },
  { value: 'Unsafe / abusive', labelKey: 'report.reasonAbusive' },
  { value: 'Other', labelKey: 'report.reasonOther' },
];

export function ReportSheet({
  post,
  onClose,
  onDone,
}: {
  post: PostCard | null;
  onClose: () => void;
  onDone: (message: string) => void;
}) {
  const { t } = useTranslation();
  const [reason, setReason] = useState(REASONS[0].value);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  async function run(action: 'report' | 'block') {
    if (!post) return;
    setBusy(true);
    setError(null);
    try {
      if (action === 'report') {
        await api.reportPost(post.post_id, reason);
        onDone(t('report.doneReport'));
      } else {
        await api.blockAuthor(post.post_id);
        onDone(t('report.doneBlock'));
      }
      onClose();
    } catch {
      setError(t('report.error'));
    } finally {
      setBusy(false);
    }
  }

  return (
    <Sheet open={!!post} onClose={onClose}>
      <h3 className="mb-1 text-base font-bold">{t('report.title')}</h3>
      <p className="mb-3 text-xs text-slate-500">{t('report.subtitle')}</p>
      <div className="mb-3 flex flex-wrap gap-2">
        {REASONS.map((r) => (
          <button
            key={r.value}
            type="button"
            onClick={() => setReason(r.value)}
            className={`rounded-full border px-3 py-1.5 text-[13px] font-semibold ${
              reason === r.value ? 'border-teal-700 bg-teal-700 text-white' : 'border-slate-200 bg-white text-slate-700'
            }`}
          >
            {t(r.labelKey)}
          </button>
        ))}
      </div>
      {error && <div className="mb-3"><Banner kind="error">{error}</Banner></div>}
      <div className="flex flex-wrap gap-2">
        <Button size="sm" disabled={busy} onClick={() => void run('report')}>
          {t('report.reportButton')}
        </Button>
        <Button size="sm" variant="ghost" disabled={busy} onClick={() => void run('block')}>
          {t('report.blockButton')}
        </Button>
        <Button size="sm" variant="ghost" onClick={onClose}>
          {t('report.cancel')}
        </Button>
      </div>
    </Sheet>
  );
}
