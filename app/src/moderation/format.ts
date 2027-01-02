import type {
  ModerationEmail,
  ModerationEmailKind,
  ModerationEmailStatus,
  ReportReasonCode,
} from '../lib/types';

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

const EMAIL_KIND_LABELS: Record<ModerationEmailKind, string> = {
  warning: 'Warning',
  author_action: 'Author email',
  reporter_outcome: 'Reporter update',
};

const EMAIL_STATUS_LABELS: Record<ModerationEmailStatus, string> = {
  queued: 'Queued',
  sending: 'Sending',
  accepted: 'Accepted',
  failed: 'Failed',
  cancelled: 'Cancelled',
};

export function moderationEmailKindLabel(kind: ModerationEmailKind): string {
  return EMAIL_KIND_LABELS[kind] ?? kind;
}

export function moderationEmailStatusLabel(status: ModerationEmailStatus): string {
  return EMAIL_STATUS_LABELS[status] ?? status;
}

export function moderationEmailBadge(emails: ModerationEmail[]): string | null {
  if (emails.length === 0) return null;
  if (emails.some((email) => email.status === 'failed')) return 'Email failed';
  if (emails.some((email) => email.status === 'queued' || email.status === 'sending')) {
    return 'Email pending';
  }
  if (emails.every((email) => email.status === 'accepted')) return 'Email accepted';
  return null;
}

export function moderationEmailAttemptsLabel(attempts: number): string {
  return attempts === 1 ? '1 attempt' : `${attempts} attempts`;
}
