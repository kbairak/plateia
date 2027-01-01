import { describe, expect, it } from 'vitest';
import {
  REPORT_DETAILS_MAX,
  REPORT_REASON_CODES,
  allowedReportReasons,
  normalizeReportDetails,
  reportReasonLabelKey,
} from './reports';

describe('reports domain', () => {
  it('uses the shared reason set and contextual sexual content labels', () => {
    expect(REPORT_REASON_CODES).toEqual([
      'spam',
      'harassment',
      'hate',
      'violence',
      'sexual_content',
      'other',
    ]);
    expect(reportReasonLabelKey('sexual_content', 'post')).toBe('report.reason.sexualPost');
    expect(reportReasonLabelKey('sexual_content', 'message')).toBe('report.reason.sexualMessage');
    expect(reportReasonLabelKey('spam', 'post')).toBe('report.reason.spam');
  });

  it('removes unmarked NSFW reporting from marked NSFW posts only', () => {
    expect(allowedReportReasons('post', true)).not.toContain('sexual_content');
    expect(allowedReportReasons('post', false)).toContain('sexual_content');
    expect(allowedReportReasons('message', true)).toContain('sexual_content');
  });

  it('normalizes and limits details text', () => {
    expect(normalizeReportDetails('  hello  ')).toBe('hello');
    expect(normalizeReportDetails('   ')).toBeNull();
    expect(REPORT_DETAILS_MAX).toBe(500);
  });
});
