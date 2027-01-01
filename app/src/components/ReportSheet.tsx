import { useEffect, useState } from 'react';
import { useTranslation } from 'react-i18next';
import { api, ApiError } from '../lib/api';
import type { ReportReasonCode } from '../lib/types';
import {
  REPORT_DETAILS_MAX,
  allowedReportReasons,
  normalizeReportDetails,
  reportReasonLabelKey,
} from '../lib/domain/reports';
import { Banner, Button, Chip, Sheet, TextArea } from './ui';

export type ReportTarget =
  | { kind: 'post'; postId: string; nsfw: boolean }
  | { kind: 'message'; messageId: string };

export function ReportSheet({
  open,
  target,
  onClose,
  onReported,
}: {
  open: boolean;
  target: ReportTarget | null;
  onClose: () => void;
  onReported: () => void;
}) {
  const { t } = useTranslation();
  const [reason, setReason] = useState<ReportReasonCode | null>(null);
  const [details, setDetails] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const targetKey = target
    ? target.kind === 'post'
      ? `post:${target.postId}:${target.nsfw ? 'nsfw' : 'sfw'}`
      : `message:${target.messageId}`
    : '';

  useEffect(() => {
    if (!open) return;
    setReason(null);
    setDetails('');
    setError(null);
    setBusy(false);
  }, [open, targetKey]);

  if (!target) return null;
  const reasons = allowedReportReasons(target.kind, target.kind === 'post' ? target.nsfw : false);
  const title =
    target.kind === 'post' ? t('report.titlePost') : t('report.titleMessage');

  async function submit() {
    if (!target || !reason || busy) return;
    setBusy(true);
    setError(null);
    try {
      const normalized = normalizeReportDetails(details);
      if (target.kind === 'post') {
        await api.reportPost(target.postId, reason, normalized);
      } else {
        await api.reportMessage(target.messageId, reason, normalized);
      }
      onClose();
      onReported();
    } catch (err) {
      const message = err instanceof ApiError ? err.message : '';
      if (message.includes('post_unavailable') || message.includes('message_unavailable')) {
        setError(t('report.errorUnavailable'));
      } else {
        setError(t('report.errorSubmit'));
      }
    } finally {
      setBusy(false);
    }
  }

  function close() {
    if (busy) return;
    onClose();
  }

  return (
    <Sheet open={open} onClose={close}>
      <h3 className="mb-1 text-base font-bold">{title}</h3>
      <p className="mb-3 text-[13px] font-bold text-slate-700">{t('report.reasonHeading')}</p>
      <div className="mb-4 flex flex-wrap gap-2">
        {reasons.map((code) => (
          <Chip
            key={code}
            active={reason === code}
            aria-pressed={reason === code}
            onClick={() => setReason(code)}
          >
            {t(reportReasonLabelKey(code, target.kind))}
          </Chip>
        ))}
      </div>
      <TextArea
        label={t('report.detailsLabel')}
        value={details}
        maxLength={REPORT_DETAILS_MAX}
        onChange={(e) => setDetails(e.target.value)}
        placeholder={t('report.detailsPlaceholder')}
      />
      {error && (
        <div className="mb-3 mt-3">
          <Banner kind="error" onClose={() => setError(null)}>
            {error}
          </Banner>
        </div>
      )}
      <div className="mt-4 flex flex-col gap-2">
        <Button className="w-full" disabled={!reason || busy} onClick={() => void submit()}>
          {t('report.submit')}
        </Button>
        <Button variant="ghost" className="w-full" disabled={busy} onClick={close}>
          {t('common.cancel')}
        </Button>
      </div>
    </Sheet>
  );
}
