import { useEffect, useState } from 'react';
import type { ModerationReportCycle } from '../lib/types';
import type { ModerationActionKind } from './ModerationConfirmDialog';
import {
  formatModerationHandle,
  formatModerationTimestamp,
  moderationEmailAttemptsLabel,
  moderationEmailBadge,
  moderationEmailKindLabel,
  moderationEmailStatusLabel,
  moderationReasonLabel,
} from './format';

function CopyableId({ label, value }: { label: string; value: string }) {
  const [status, setStatus] = useState<'idle' | 'copied' | 'failed'>('idle');

  useEffect(() => {
    if (status === 'idle') return;
    const timer = window.setTimeout(() => setStatus('idle'), 1600);
    return () => window.clearTimeout(timer);
  }, [status]);

  async function copy() {
    try {
      if (!navigator.clipboard || typeof navigator.clipboard.writeText !== 'function') {
        throw new Error('clipboard_unavailable');
      }
      await navigator.clipboard.writeText(value);
      setStatus('copied');
    } catch {
      setStatus('failed');
    }
  }

  return (
    <div className="min-w-0">
      <div className="text-[11px] font-bold uppercase tracking-wider text-slate-500">{label}</div>
      <div className="mt-1 flex min-w-0 items-center gap-2">
        <code className="min-w-0 flex-1 select-all break-all rounded-md bg-slate-100 px-2 py-1 text-xs text-slate-700">
          {value}
        </code>
        <button
          type="button"
          onClick={() => void copy()}
          aria-label={`Copy ${label}`}
          className="shrink-0 rounded-md border border-slate-300 bg-white px-2 py-1 text-xs font-semibold text-slate-700 hover:bg-slate-50 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-slate-700"
        >
          {status === 'copied' ? 'Copied' : status === 'failed' ? 'Copy failed' : 'Copy'}
        </button>
      </div>
    </div>
  );
}

function DetailRow({ label, children }: { label: string; children: React.ReactNode }) {
  return (
    <div>
      <dt className="text-[11px] font-bold uppercase tracking-wider text-slate-500">{label}</dt>
      <dd className="mt-0.5 text-sm text-slate-800">{children}</dd>
    </div>
  );
}

export function ModerationCycleCard({
  cycle,
  expanded,
  actionsDisabled,
  onToggle,
  onRequestAction,
  onRetryEmail,
  retryingEmailId,
}: {
  cycle: ModerationReportCycle;
  expanded: boolean;
  actionsDisabled: boolean;
  onToggle: () => void;
  onRequestAction: (action: ModerationActionKind) => void;
  onRetryEmail: (emailId: string) => void;
  retryingEmailId: string | null;
}) {
  const detailId = `moderation-cycle-${cycle.cycle_id}`;
  const targetLabel = cycle.target_kind === 'post' ? 'Post report' : 'Message report';
  const emailBadge = moderationEmailBadge(cycle.emails);
  const hasWarning = cycle.emails.some((email) => email.kind === 'warning');
  const standingLabel =
    cycle.target_standing === 'banned'
      ? 'Banned'
      : cycle.target_standing === 'suspended'
        ? `Suspended${
            cycle.target_suspended_until
              ? ` until ${formatModerationTimestamp(cycle.target_suspended_until)}`
              : ''
          }`
        : 'Active';

  return (
    <li className="overflow-hidden rounded-xl border border-slate-200 bg-white shadow-sm">
      <button
        type="button"
        onClick={onToggle}
        aria-expanded={expanded}
        aria-controls={detailId}
        className="flex w-full flex-col gap-1 px-5 py-4 text-left hover:bg-slate-50 focus-visible:outline-2 focus-visible:outline-inset focus-visible:outline-slate-700"
      >
        <div className="flex flex-wrap items-center gap-2">
          <span className="rounded-full bg-slate-100 px-2.5 py-0.5 text-xs font-bold uppercase tracking-wide text-slate-700">
            {targetLabel}
          </span>
          <span className="text-sm font-semibold text-slate-900">
            {cycle.report_count} {cycle.report_count === 1 ? 'report' : 'reports'}
          </span>
          <span className="text-sm text-slate-500">
            Opened {formatModerationTimestamp(cycle.opened_at)}
          </span>
          {cycle.closed_at && cycle.resolution && (
            <span className="rounded-full bg-slate-200 px-2.5 py-0.5 text-xs font-bold uppercase tracking-wide text-slate-700">
              {cycle.resolution === 'dismissed' ? 'Dismissed' : 'Actioned'}
            </span>
          )}
          {emailBadge && (
            <span className="rounded-full bg-sky-100 px-2.5 py-0.5 text-xs font-bold uppercase tracking-wide text-sky-900">
              {emailBadge}
            </span>
          )}
          <span className="ml-auto text-xs font-bold uppercase tracking-wide text-slate-500">
            {expanded ? 'Collapse' : 'Expand'}
          </span>
        </div>
        <div className="truncate font-mono text-xs text-slate-500">{cycle.cycle_id}</div>
      </button>

      {expanded && (
        <div id={detailId} className="border-t border-slate-200 bg-slate-50/70 px-5 py-5">
          <div className="grid gap-4 sm:grid-cols-2">
            <CopyableId label="Cycle ID" value={cycle.cycle_id} />
            <CopyableId label="Target ID" value={cycle.target_id} />
            {cycle.target_kind === 'message' && (
              <CopyableId label="Thread ID" value={cycle.message.thread_id} />
            )}
          </div>
          {cycle.closed_at && cycle.resolution && (
            <dl className="mt-3 grid gap-3 sm:grid-cols-2">
              <DetailRow label="Resolution">
                {cycle.resolution === 'dismissed' ? 'Dismissed' : 'Actioned'}
              </DetailRow>
              <DetailRow label="Resolved">
                {formatModerationTimestamp(cycle.closed_at)}
              </DetailRow>
            </dl>
          )}

          <section className="mt-6" aria-labelledby={`${detailId}-reports`}>
            <h3 id={`${detailId}-reports`} className="text-sm font-bold text-slate-900">
              Reports
            </h3>
            <ul className="mt-2 space-y-2">
              {cycle.reports.map((report, index) => (
                <li
                  key={`${report.created_at}-${index}`}
                  className="rounded-lg border border-slate-200 bg-white p-3"
                >
                  <div className="flex flex-wrap items-center gap-x-3 gap-y-1 text-xs text-slate-500">
                    <span className="font-semibold text-slate-800">
                      {formatModerationHandle(report.reporter_handle)}
                    </span>
                    <span>{moderationReasonLabel(report.reason_code)}</span>
                    <span>{formatModerationTimestamp(report.created_at)}</span>
                  </div>
                  <p className="mt-2 whitespace-pre-wrap break-words text-sm text-slate-800">
                    {report.details ?? 'No additional details'}
                  </p>
                </li>
              ))}
            </ul>
          </section>

          {cycle.target_kind === 'post' ? (
            <section className="mt-6" aria-labelledby={`${detailId}-post`}>
              <h3 id={`${detailId}-post`} className="text-sm font-bold text-slate-900">
                Reported post
              </h3>
              <p className="mt-2 whitespace-pre-wrap break-words rounded-lg border border-slate-200 bg-white p-3 text-sm text-slate-900">
                {cycle.post.text}
              </p>
              <dl className="mt-3 grid gap-3 sm:grid-cols-3">
                <DetailRow label="Author">{formatModerationHandle(cycle.post.author_handle)}</DetailRow>
                <DetailRow label="Language">{cycle.post.lang}</DetailRow>
                <DetailRow label="NSFW">{cycle.post.nsfw ? 'Marked NSFW' : 'Not marked NSFW'}</DetailRow>
                <DetailRow label="Area">{cycle.post.area_label ?? '—'}</DetailRow>
                <DetailRow label="Status">{cycle.post.status}</DetailRow>
                <DetailRow label="Moderation">
                  {cycle.post.moderation_hidden ? 'Hidden by moderation' : 'Visible'}
                </DetailRow>
                <DetailRow label="Created">{formatModerationTimestamp(cycle.post.created_at)}</DetailRow>
              </dl>
            </section>
          ) : (
            <section className="mt-6" aria-labelledby={`${detailId}-message`}>
              <h3 id={`${detailId}-message`} className="text-sm font-bold text-slate-900">
                Reported message context
              </h3>
              <dl className="mt-2">
                <DetailRow label="Moderation">
                  {cycle.message.moderation_hidden ? 'Hidden by moderation' : 'Visible'}
                </DetailRow>
              </dl>
              <p className="mt-3 rounded-lg border border-slate-200 bg-white p-3 text-sm text-slate-700">
                <span className="font-semibold text-slate-900">Linked post: </span>
                {cycle.message.post_excerpt ?? 'Linked post unavailable'}
              </p>
              <ol className="mt-3 space-y-2">
                {cycle.message.messages.map((message) => (
                  <li
                    key={message.id}
                    className={`rounded-lg border p-3 ${
                      message.is_reported
                        ? 'border-amber-500 bg-amber-50'
                        : 'border-slate-200 bg-white'
                    }`}
                  >
                    <div className="flex flex-wrap items-center gap-x-3 gap-y-1 text-xs text-slate-500">
                      <span className="font-semibold text-slate-800">
                        {formatModerationHandle(message.sender_handle)}
                      </span>
                      <span>{formatModerationTimestamp(message.created_at)}</span>
                      {message.is_reported && (
                        <span className="rounded-full bg-amber-200 px-2 py-0.5 text-[11px] font-bold uppercase tracking-wide text-amber-900">
                          Reported message
                        </span>
                      )}
                      {message.moderation_hidden && (
                        <span className="rounded-full bg-red-100 px-2 py-0.5 text-[11px] font-bold uppercase tracking-wide text-red-900">
                          Hidden by moderation
                        </span>
                      )}
                    </div>
                    <p className="mt-2 whitespace-pre-wrap break-words text-sm text-slate-900">
                      {message.body}
                    </p>
                  </li>
                ))}
              </ol>
            </section>
          )}

          <section className="mt-6 border-t border-slate-200 pt-4" aria-labelledby={`${detailId}-actions`}>
            <h3 id={`${detailId}-actions`} className="text-sm font-bold text-slate-900">
              Actions
            </h3>
            <div className="mt-2 text-xs text-slate-600">
              Account standing: <strong className="text-slate-900">{standingLabel}</strong>
            </div>
            <div className="mt-3 flex flex-wrap gap-2">
              {cycle.target_standing === 'active' && (
                <>
                  <button
                    type="button"
                    disabled={actionsDisabled}
                    onClick={() => onRequestAction('suspend-user')}
                    className="rounded-lg border border-amber-400 bg-amber-50 px-3 py-1.5 text-xs font-bold text-amber-950 hover:bg-amber-100 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-amber-800 disabled:cursor-not-allowed disabled:opacity-50"
                  >
                    Suspend account
                  </button>
                  <button
                    type="button"
                    disabled={actionsDisabled}
                    onClick={() => onRequestAction('ban-user')}
                    className="rounded-lg border border-red-400 bg-red-50 px-3 py-1.5 text-xs font-bold text-red-950 hover:bg-red-100 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-red-800 disabled:cursor-not-allowed disabled:opacity-50"
                  >
                    Ban account
                  </button>
                </>
              )}
              {cycle.target_standing === 'suspended' && (
                <>
                  <button
                    type="button"
                    disabled={actionsDisabled}
                    onClick={() => onRequestAction('lift-suspension')}
                    className="rounded-lg border border-slate-400 bg-white px-3 py-1.5 text-xs font-bold text-slate-900 hover:bg-slate-100 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-slate-700 disabled:cursor-not-allowed disabled:opacity-50"
                  >
                    Lift suspension
                  </button>
                  <button
                    type="button"
                    disabled={actionsDisabled}
                    onClick={() => onRequestAction('ban-user')}
                    className="rounded-lg border border-red-400 bg-red-50 px-3 py-1.5 text-xs font-bold text-red-950 hover:bg-red-100 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-red-800 disabled:cursor-not-allowed disabled:opacity-50"
                  >
                    Ban account
                  </button>
                </>
              )}
              {cycle.target_standing === 'banned' && (
                <button
                  type="button"
                  disabled={actionsDisabled}
                  onClick={() => onRequestAction('unban-user')}
                  className="rounded-lg border border-slate-400 bg-white px-3 py-1.5 text-xs font-bold text-slate-900 hover:bg-slate-100 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-slate-700 disabled:cursor-not-allowed disabled:opacity-50"
                >
                  Unban account
                </button>
              )}
              {cycle.target_kind === 'post' && (
                <button
                  type="button"
                  disabled={actionsDisabled}
                  onClick={() =>
                    onRequestAction(cycle.post.moderation_hidden ? 'restore-post' : 'hide-post')
                  }
                  className="rounded-lg border border-slate-400 bg-white px-3 py-1.5 text-xs font-bold text-slate-900 hover:bg-slate-100 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-slate-700 disabled:cursor-not-allowed disabled:opacity-50"
                >
                  {cycle.post.moderation_hidden ? 'Restore post' : 'Hide post'}
                </button>
              )}
              {cycle.target_kind === 'message' && (
                <button
                  type="button"
                  disabled={actionsDisabled}
                  onClick={() =>
                    onRequestAction(
                      cycle.message.moderation_hidden ? 'restore-message' : 'hide-message',
                    )
                  }
                  className="rounded-lg border border-slate-400 bg-white px-3 py-1.5 text-xs font-bold text-slate-900 hover:bg-slate-100 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-slate-700 disabled:cursor-not-allowed disabled:opacity-50"
                >
                  {cycle.message.moderation_hidden ? 'Restore message' : 'Hide message'}
                </button>
              )}
              {!hasWarning && (
                <button
                  type="button"
                  disabled={actionsDisabled}
                  onClick={() => onRequestAction('warn-user')}
                  className="rounded-lg border border-slate-400 bg-white px-3 py-1.5 text-xs font-bold text-slate-900 hover:bg-slate-100 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-slate-700 disabled:cursor-not-allowed disabled:opacity-50"
                >
                  Warn user
                </button>
              )}
              {cycle.closed_at === null && (
                <>
                  <button
                    type="button"
                    disabled={actionsDisabled}
                    onClick={() => onRequestAction('dismiss')}
                    className="rounded-lg border border-slate-300 bg-white px-3 py-1.5 text-xs font-semibold text-slate-800 hover:bg-slate-100 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-slate-700 disabled:cursor-not-allowed disabled:opacity-50"
                  >
                    Dismiss reports
                  </button>
                  <button
                    type="button"
                    disabled={actionsDisabled}
                    onClick={() => onRequestAction('actioned')}
                    className="rounded-lg border border-slate-300 bg-white px-3 py-1.5 text-xs font-semibold text-slate-800 hover:bg-slate-100 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-slate-700 disabled:cursor-not-allowed disabled:opacity-50"
                  >
                    Mark actioned
                  </button>
                </>
              )}
            </div>
          </section>

          <section className="mt-6 border-t border-slate-200 pt-4" aria-labelledby={`${detailId}-emails`}>
            <h3 id={`${detailId}-emails`} className="text-sm font-bold text-slate-900">
              Emails
            </h3>
            {cycle.emails.length === 0 ? (
              <p className="mt-2 text-sm text-slate-600">No emails for this cycle.</p>
            ) : (
              <ul className="mt-2 space-y-2">
                {cycle.emails.map((email) => (
                  <li
                    key={email.id}
                    className="rounded-lg border border-slate-200 bg-white p-3"
                  >
                    <div className="flex flex-wrap items-center gap-x-3 gap-y-1 text-xs text-slate-500">
                      <span className="font-semibold text-slate-800">
                        {formatModerationHandle(email.recipient_handle)}
                      </span>
                      <span>{moderationEmailKindLabel(email.kind)}</span>
                      <span className="font-semibold text-slate-800">
                        {moderationEmailStatusLabel(email.status)}
                      </span>
                      <span>{moderationEmailAttemptsLabel(email.attempts)}</span>
                      <span>Queued {formatModerationTimestamp(email.queued_at)}</span>
                      {email.last_attempt_at && (
                        <span>Last attempt {formatModerationTimestamp(email.last_attempt_at)}</span>
                      )}
                      {email.accepted_at && (
                        <span>Accepted {formatModerationTimestamp(email.accepted_at)}</span>
                      )}
                    </div>
                    {email.last_error && (
                      <p className="mt-2 break-words text-xs text-red-800">{email.last_error}</p>
                    )}
                    {email.status === 'failed' && (
                      <button
                        type="button"
                        disabled={actionsDisabled || retryingEmailId === email.id}
                        onClick={() => onRetryEmail(email.id)}
                        className="mt-2 rounded-md border border-red-300 bg-white px-2.5 py-1 text-xs font-bold text-red-900 hover:bg-red-50 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-red-800 disabled:cursor-not-allowed disabled:opacity-50"
                      >
                        {retryingEmailId === email.id ? 'Retrying…' : 'Retry'}
                      </button>
                    )}
                  </li>
                ))}
              </ul>
            )}
          </section>
        </div>
      )}
    </li>
  );
}
