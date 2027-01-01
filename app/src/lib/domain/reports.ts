import type { ReportReasonCode } from '../types';

export const REPORT_DETAILS_MAX = 500;

export const REPORT_REASON_CODES: ReportReasonCode[] = [
  'spam',
  'harassment',
  'hate',
  'violence',
  'sexual_content',
  'other',
];

export function reportReasonLabelKey(
  code: ReportReasonCode,
  kind: 'post' | 'message',
): string {
  if (code === 'sexual_content') {
    return kind === 'post' ? 'report.reason.sexualPost' : 'report.reason.sexualMessage';
  }
  return `report.reason.${code}`;
}

export function allowedReportReasons(
  kind: 'post' | 'message',
  nsfw: boolean,
): ReportReasonCode[] {
  if (kind === 'post' && nsfw) {
    return REPORT_REASON_CODES.filter((code) => code !== 'sexual_content');
  }
  return REPORT_REASON_CODES;
}

export function normalizeReportDetails(details: string): string | null {
  const trimmed = details.trim();
  return trimmed.length > 0 ? trimmed : null;
}
