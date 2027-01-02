import type { ReportReasonCode } from '../lib/types';

const REASON_LABELS: Record<ReportReasonCode, string> = {
  spam: 'Spam',
  harassment: 'Harassment or abuse',
  hate: 'Hate',
  violence: 'Violence or threats',
  sexual_content: 'Sexual content',
  other: 'Other',
};

const timestampFormatter = new Intl.DateTimeFormat('en-US', {
  dateStyle: 'medium',
  timeStyle: 'short',
});

export function moderationReasonLabel(code: ReportReasonCode): string {
  return REASON_LABELS[code] ?? code;
}

export function formatModerationTimestamp(iso: string): string {
  const date = new Date(iso);
  if (Number.isNaN(date.getTime())) return iso;
  return timestampFormatter.format(date);
}

export function formatModerationHandle(handle: string | null): string {
  return handle ? `@${handle}` : 'Unknown';
}
