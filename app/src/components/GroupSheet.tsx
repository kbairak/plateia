import { useEffect, useState } from 'react';
import { useTranslation } from 'react-i18next';
import { api } from '../lib/api';
import type { GroupCandidate } from '../lib/types';
import { Banner, Button, Sheet } from './ui';

/** Author-only member picker for a post's group chat. */
export function GroupSheet({
  open,
  postId,
  allowAdd = true,
  onClose,
  onSaved,
}: {
  open: boolean;
  postId: string | null;
  allowAdd?: boolean;
  onClose: () => void;
  onSaved: () => void;
}) {
  const { t } = useTranslation();
  const [candidates, setCandidates] = useState<GroupCandidate[]>([]);
  const [selected, setSelected] = useState<Set<string>>(new Set());
  const [loading, setLoading] = useState(false);
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [pendingBlock, setPendingBlock] = useState<GroupCandidate | null>(null);
  const [blockBusy, setBlockBusy] = useState(false);
  const [blockError, setBlockError] = useState<string | null>(null);

  useEffect(() => {
    if (!open || !postId) return;
    let active = true;
    setLoading(true);
    setError(null);
    setPendingBlock(null);
    setBlockError(null);
    setCandidates([]);
    setSelected(new Set());
    api
      .getPostGroupCandidates(postId)
      .then((rows) => {
        if (!active) return;
        setCandidates(rows);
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
      await api.syncPostGroupMembers(postId, [...selected]);
      onSaved();
    } catch {
      setError(t('group.error'));
    } finally {
      setSaving(false);
    }
  }

  async function blockMember() {
    if (!pendingBlock) return;
    setBlockBusy(true);
    setBlockError(null);
    try {
      await api.blockUser(pendingBlock.user_id);
      setPendingBlock(null);
      onSaved();
    } catch {
      setBlockError(t('group.blockError'));
    } finally {
      setBlockBusy(false);
    }
  }

  const canSave = !saving && !loading && selected.size > 0;
  const visibleCandidates = allowAdd ? candidates : candidates.filter((candidate) => candidate.in_group);

  return (
    <Sheet open={open} onClose={onClose}>
      {pendingBlock ? (
        <>
          <h3 className="mb-1 text-base font-bold">
            {t('group.blockTitle', { handle: pendingBlock.handle })}
          </h3>
          <p className="mb-4 text-sm leading-relaxed text-slate-600">
            {t('group.blockBody', { handle: pendingBlock.handle })}
          </p>
          {blockError && (
            <div className="mb-3">
              <Banner kind="error" onClose={() => setBlockError(null)}>
                {blockError}
              </Banner>
            </div>
          )}
          <div className="flex flex-col gap-2">
            <Button variant="danger" className="w-full" disabled={blockBusy} onClick={() => void blockMember()}>
              {t('group.blockConfirm')}
            </Button>
            <Button
              variant="ghost"
              className="w-full"
              disabled={blockBusy}
              onClick={() => {
                setPendingBlock(null);
                setBlockError(null);
              }}
            >
              {t('common.cancel')}
            </Button>
          </div>
        </>
      ) : (
        <>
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
          ) : visibleCandidates.length === 0 ? (
            <p className="mb-4 py-2 text-sm text-slate-500">{t('group.noCandidates')}</p>
          ) : (
            <ul className="mb-4 space-y-1">
              {visibleCandidates.map((candidate) => (
                <li key={candidate.user_id}>
                  <div className="flex items-center gap-2 rounded-xl border border-slate-200 px-3 py-2.5">
                    <label className="flex flex-1 cursor-pointer items-center gap-3">
                      <input
                        type="checkbox"
                        className="h-4 w-4 accent-teal-700"
                        checked={selected.has(candidate.user_id)}
                        onChange={() => toggle(candidate.user_id)}
                      />
                      <span className="font-semibold">
                        {candidate.blocked_by_me
                          ? t('chats.blockedHandle', { handle: candidate.handle })
                          : `@${candidate.handle}`}
                      </span>
                    </label>
                    {candidate.in_group && !candidate.blocked_by_me && (
                      <Button
                        size="sm"
                        variant="ghost"
                        className="shrink-0"
                        onClick={() => {
                          setBlockError(null);
                          setPendingBlock(candidate);
                        }}
                      >
                        {t('group.block')}
                      </Button>
                    )}
                  </div>
                </li>
              ))}
            </ul>
          )}
          <div className="flex flex-col gap-2">
            <Button className="w-full" disabled={!canSave} onClick={() => void save()}>
              {saving ? t('group.saving') : t('group.save')}
            </Button>
            <Button variant="ghost" className="w-full" onClick={onClose}>
              {t('common.cancel')}
            </Button>
          </div>
        </>
      )}
    </Sheet>
  );
}
