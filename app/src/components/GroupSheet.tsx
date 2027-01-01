import { useEffect, useState } from 'react';
import { useTranslation } from 'react-i18next';
import { api } from '../lib/api';
import type { GroupCandidate } from '../lib/types';
import { Banner, Button, Sheet } from './ui';

/** Author-only member picker for a post's single group chat. */
export function GroupSheet({
  open,
  postId,
  onClose,
  onSaved,
}: {
  open: boolean;
  postId: string | null;
  onClose: () => void;
  onSaved: (threadId: string | null) => void;
}) {
  const { t } = useTranslation();
  const [candidates, setCandidates] = useState<GroupCandidate[]>([]);
  const [selected, setSelected] = useState<Set<string>>(new Set());
  const [groupThreadId, setGroupThreadId] = useState<string | null>(null);
  const [loading, setLoading] = useState(false);
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    if (!open || !postId) return;
    let active = true;
    setLoading(true);
    setError(null);
    setCandidates([]);
    setSelected(new Set());
    setGroupThreadId(null);
    api
      .getPostGroupCandidates(postId)
      .then((rows) => {
        if (!active) return;
        setCandidates(rows);
        setGroupThreadId(rows.find((row) => row.group_thread_id)?.group_thread_id ?? null);
        setSelected(new Set(rows.filter((row) => row.in_group).map((row) => row.user_id)));
      })
      .catch(() => {
        if (active) setError(t('group.error'));
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [open, postId, t]);

  function toggle(userId: string) {
    setSelected((prev) => {
      const next = new Set(prev);
      if (next.has(userId)) next.delete(userId);
      else next.add(userId);
      return next;
    });
  }

  async function save() {
    if (!postId) return;
    setSaving(true);
    setError(null);
    try {
      const threadId = await api.syncPostGroupMembers(postId, [...selected]);
      onSaved(threadId);
    } catch {
      setError(t('group.error'));
    } finally {
      setSaving(false);
    }
  }

  const canSave = !saving && !loading && (groupThreadId !== null || selected.size > 0);

  return (
    <Sheet open={open} onClose={onClose}>
      <h3 className="mb-1 text-base font-bold">{t('group.title')}</h3>
      <p className="mb-3 text-xs text-slate-500">{t('group.subtitle')}</p>
      {error && (
        <div className="mb-3">
          <Banner kind="error" onClose={() => setError(null)}>
            {error}
          </Banner>
        </div>
      )}
      {loading ? (
        <p className="py-4 text-center text-sm text-slate-500">{t('common.loading')}</p>
      ) : candidates.length === 0 ? (
        <p className="mb-4 py-2 text-sm text-slate-500">{t('group.noCandidates')}</p>
      ) : (
        <ul className="mb-4 space-y-1">
          {candidates.map((candidate) => (
            <li key={candidate.user_id}>
              <label className="flex cursor-pointer items-center gap-3 rounded-xl border border-slate-200 px-3 py-2.5">
                <input
                  type="checkbox"
                  className="h-4 w-4 accent-teal-700"
                  checked={selected.has(candidate.user_id)}
                  onChange={() => toggle(candidate.user_id)}
                />
                <span className="font-semibold">@{candidate.handle}</span>
              </label>
            </li>
          ))}
        </ul>
      )}
      <div className="flex flex-col gap-2">
        {groupThreadId && (
          <Button
            variant="ghost"
            className="w-full"
            disabled={saving || loading}
            onClick={() => onSaved(groupThreadId)}
          >
            {t('group.open')}
          </Button>
        )}
        <Button className="w-full" disabled={!canSave} onClick={() => void save()}>
          {saving ? t('group.saving') : t('group.save')}
        </Button>
        <Button variant="ghost" className="w-full" onClick={onClose}>
          {t('common.cancel')}
        </Button>
      </div>
    </Sheet>
  );
}
