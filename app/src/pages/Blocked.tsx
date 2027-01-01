import { useCallback, useEffect, useState } from 'react';
import { useTranslation } from 'react-i18next';
import { useNavigate } from 'react-router-dom';
import { api } from '../lib/api';
import type { ActiveBlock } from '../lib/types';
import { Banner, Button, EmptyState, RelativeTime, Sheet, Splash } from '../components/ui';

export default function Blocked() {
  const { t } = useTranslation();
  const navigate = useNavigate();
  const [blocks, setBlocks] = useState<ActiveBlock[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [target, setTarget] = useState<ActiveBlock | null>(null);
  const [unblocking, setUnblocking] = useState(false);
  const [unblockError, setUnblockError] = useState<string | null>(null);

  const load = useCallback(async () => {
    setLoading(true);
    try {
      setBlocks(await api.getMyBlocks());
      setError(null);
    } catch {
      setError(t('blocked.errorLoad'));
    } finally {
      setLoading(false);
    }
  }, [t]);

  useEffect(() => {
    void load();
  }, [load]);

  async function unblock() {
    if (!target) return;
    setUnblocking(true);
    setUnblockError(null);
    try {
      await api.unblockUser(target.target_id);
      setTarget(null);
      await load();
    } catch {
      setUnblockError(t('blocked.unblockError'));
    } finally {
      setUnblocking(false);
    }
  }

  function closeSheet() {
    if (unblocking) return;
    setTarget(null);
    setUnblockError(null);
  }

  return (
    <div className="p-4">
      <div className="mb-4 flex items-center justify-between">
        <button type="button" className="text-sm font-semibold text-teal-700" onClick={() => navigate('/settings')}>
          {t('blocked.back')}
        </button>
      </div>
      <h2 className="mb-4 text-xs font-bold uppercase tracking-wider text-slate-500">{t('blocked.title')}</h2>

      {error && (
        <div className="mb-3">
          <Banner kind="error" onClose={() => setError(null)}>
            {error}
          </Banner>
        </div>
      )}

      {loading ? (
        <Splash label={t('blocked.loading')} />
      ) : blocks.length === 0 ? (
        <EmptyState title={t('blocked.empty')} />
      ) : (
        <ul className="space-y-3">
          {blocks.map((block) => (
            <li
              key={block.target_id}
              className="flex items-center justify-between gap-3 rounded-2xl border border-slate-200 bg-white p-4"
            >
              <div className="min-w-0">
                <div className="truncate font-bold">@{block.handle}</div>
                <div className="mt-0.5 text-[12px] text-slate-400">
                  <RelativeTime iso={block.started_at} />
                </div>
              </div>
              <Button
                size="sm"
                variant="ghost"
                className="shrink-0"
                onClick={() => {
                  setUnblockError(null);
                  setTarget(block);
                }}
              >
                {t('blocked.unblock')}
              </Button>
            </li>
          ))}
        </ul>
      )}

      <Sheet open={target !== null} onClose={closeSheet}>
        <h3 className="mb-1 text-base font-bold">
          {target ? t('blocked.unblockTitle', { handle: target.handle }) : ''}
        </h3>
        <p className="mb-4 text-sm leading-relaxed text-slate-600">
          {target ? t('blocked.unblockBody', { handle: target.handle }) : ''}
        </p>
        {unblockError && (
          <div className="mb-3">
            <Banner kind="error" onClose={() => setUnblockError(null)}>
              {unblockError}
            </Banner>
          </div>
        )}
        <div className="flex flex-col gap-2">
          <Button variant="danger" className="w-full" disabled={unblocking} onClick={() => void unblock()}>
            {t('blocked.unblock')}
          </Button>
          <Button variant="ghost" className="w-full" disabled={unblocking} onClick={closeSheet}>
            {t('common.cancel')}
          </Button>
        </div>
      </Sheet>
    </div>
  );
}
