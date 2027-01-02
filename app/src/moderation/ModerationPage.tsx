import { useCallback, useEffect, useRef, useState } from 'react';
import { api, ApiError } from '../lib/api';
import type {
  ModerationCycleStatusFilter,
  ModerationEmailStatusFilter,
  ModerationReportCycle,
} from '../lib/types';
import NotFound from '../pages/NotFound';
import {
  ModerationConfirmDialog,
  type ModerationActionKind,
} from './ModerationConfirmDialog';
import { ModerationCycleCard } from './ModerationCycleCard';

type ListFailure = 'refresh' | 'loadMore' | null;

interface ConfirmState {
  cycle: ModerationReportCycle;
  action: ModerationActionKind;
}

interface ResultNotice {
  message: string;
  cycleId: string;
}

function isAccessDenied(error: unknown): boolean {
  return error instanceof ApiError && error.code === 'moderator_access_denied';
}

function actionCopy(action: ModerationActionKind): {
  title: string;
  description: string;
  confirmLabel: string;
} {
  switch (action) {
    case 'dismiss':
      return {
        title: 'Dismiss report cycle?',
        description: 'Close this report cycle as dismissed? The reported content will not be changed.',
        confirmLabel: 'Dismiss reports',
      };
    case 'actioned':
      return {
        title: 'Mark report cycle actioned?',
        description:
          'Close this report cycle as actioned? This does not hide or change the reported content.',
        confirmLabel: 'Mark actioned',
      };
    case 'hide-post':
      return {
        title: 'Hide this post?',
        description:
          'Hide this post from discovery and new interactions? Existing chats keep working. The report cycle stays open.',
        confirmLabel: 'Hide post',
      };
    case 'restore-post':
      return {
        title: 'Restore this post?',
        description:
          'Restore this post to its normal visibility? Its lifecycle status, expiry, and report cycles stay unchanged.',
        confirmLabel: 'Restore post',
      };
    case 'hide-message':
      return {
        title: 'Hide this message?',
        description:
          'Hide this message from participants? Existing chats keep working. The report cycle stays open.',
        confirmLabel: 'Hide message',
      };
    case 'restore-message':
      return {
        title: 'Restore this message?',
        description:
          'Restore this message to participants? Its thread and report cycles stay unchanged.',
        confirmLabel: 'Restore message',
      };
    case 'suspend-user':
      return {
        title: 'Suspend account?',
        description:
          'Fully lock this account for the selected period? Existing content will not be changed.',
        confirmLabel: 'Suspend account',
      };
    case 'lift-suspension':
      return {
        title: 'Lift suspension?',
        description:
          'Restore this account’s access immediately? Existing content is unchanged.',
        confirmLabel: 'Lift suspension',
      };
    case 'ban-user':
      return {
        title: 'Ban account?',
        description:
          'Indefinitely lock this account until unbanned? Existing content will not be changed.',
        confirmLabel: 'Ban account',
      };
    case 'unban-user':
      return {
        title: 'Unban account?',
        description:
          'Restore this account’s access immediately? Existing content is unchanged.',
        confirmLabel: 'Unban account',
      };
    case 'warn-user':
      return {
        title: 'Warn this user?',
        description:
          'Queue a community-rules warning email tied to the reported content? This does not hide content or restrict the account.',
        confirmLabel: 'Send warning',
      };
  }
}

function hasEmailOption(action: ModerationActionKind): boolean {
  return (
    action === 'dismiss' ||
    action === 'actioned' ||
    action === 'hide-post' ||
    action === 'hide-message' ||
    action === 'suspend-user' ||
    action === 'ban-user'
  );
}

function emailOptionLabel(action: ModerationActionKind, cycle: ModerationReportCycle): string {
  switch (action) {
    case 'hide-post':
      return 'Also email the author';
    case 'hide-message':
      return 'Also email the sender';
    case 'suspend-user':
    case 'ban-user':
      return 'Also email the user';
    case 'dismiss':
    case 'actioned':
      return `Also email the ${cycle.report_count} ${
        cycle.report_count === 1 ? 'reporter' : 'reporters'
      }`;
    default:
      return '';
  }
}

function resultNoticeMessage(
  action: ModerationActionKind,
  cycle: ModerationReportCycle,
  emailSelected: boolean,
): string | null {
  if (action === 'warn-user') return 'Warning email queued.';
  if (!emailSelected) return null;
  if (action === 'dismiss' || action === 'actioned') {
    const count = cycle.report_count;
    return `Cycle resolved. ${count} ${count === 1 ? 'email' : 'emails'} queued.`;
  }
  if (action === 'hide-post') return 'Post hidden. Email queued.';
  if (action === 'hide-message') return 'Message hidden. Email queued.';
  if (action === 'suspend-user') return 'Account suspended. Email queued.';
  if (action === 'ban-user') return 'Account banned. Email queued.';
  return null;
}

function errorText(error: unknown): string {
  return error instanceof Error ? error.message : '';
}

function actionErrorMessage(error: unknown, action: ModerationActionKind): string {
  const text = errorText(error);
  if (text.includes('report_cycle_already_resolved')) {
    return 'This report cycle was already resolved. Refresh to see the latest state.';
  }
  if (text.includes('post_already_hidden') || (action === 'hide-post' && text.includes('post_already_hidden'))) {
    return 'This post is already hidden. Refresh to see the latest state.';
  }
  if (text.includes('post_not_hidden')) {
    return 'This post is no longer hidden. Refresh to see the latest state.';
  }
  if (text.includes('message_already_hidden')) {
    return 'This message is already hidden. Refresh to see the latest state.';
  }
  if (text.includes('message_not_hidden')) {
    return 'This message is no longer hidden. Refresh to see the latest state.';
  }
  if (
    text.includes('report_cycle_unavailable') ||
    text.includes('post_unavailable') ||
    text.includes('message_unavailable')
  ) {
    return 'This report or content is no longer available.';
  }
  if (text.includes('post_not_report_linked')) {
    return 'This post is no longer linked to a report cycle.';
  }
  if (text.includes('message_not_report_linked')) {
    return 'This message is no longer linked to a report cycle.';
  }
  if (text.includes('warning_already_issued')) {
    return 'A warning has already been issued for this report cycle. Refresh to see the latest state.';
  }
  if (text.includes('invalid_suspension_days')) {
    return 'Choose a suspension between 1 and 30 days.';
  }
  if (text.includes('user_is_banned')) {
    return 'This account is banned. Unban it before suspending.';
  }
  if (text.includes('user_not_suspended')) {
    return 'This account is not currently suspended. Refresh to see the latest state.';
  }
  if (text.includes('user_already_banned')) {
    return 'This account is already banned. Refresh to see the latest state.';
  }
  if (text.includes('user_not_banned')) {
    return 'This account is not banned. Refresh to see the latest state.';
  }
  if (text.includes('cannot_restrict_self')) {
    return 'You cannot restrict your own account.';
  }
  if (text.includes('moderator_target_forbidden')) {
    return 'Moderator accounts cannot be restricted.';
  }
  if (text.includes('user_not_report_linked')) {
    return 'This account is no longer linked to a report cycle.';
  }
  if (text.includes('user_unavailable')) {
    return 'This account is no longer available.';
  }
  if (text.includes('account_restricted')) {
    return 'Your account is restricted.';
  }
  return 'The moderation action failed. Try again.';
}

function retryErrorMessage(error: unknown): string {
  const text = errorText(error);
  if (text.includes('email_not_retryable')) {
    return 'This email can no longer be retried. Refresh to see the latest state.';
  }
  if (text.includes('email_unavailable')) {
    return 'This email is no longer available.';
  }
  if (text.includes('account_restricted')) {
    return 'Your account is restricted.';
  }
  return 'The email retry failed. Try again.';
}

function isStaleActionError(error: unknown): boolean {
  const text = errorText(error);
  return (
    text.includes('report_cycle_already_resolved') ||
    text.includes('post_already_hidden') ||
    text.includes('post_not_hidden') ||
    text.includes('message_already_hidden') ||
    text.includes('message_not_hidden') ||
    text.includes('warning_already_issued') ||
    text.includes('user_is_banned') ||
    text.includes('user_not_suspended') ||
    text.includes('user_already_banned') ||
    text.includes('user_not_banned')
  );
}

export default function ModerationPage() {
  const [cycles, setCycles] = useState<ModerationReportCycle[]>([]);
  const [nextCursor, setNextCursor] = useState<string | null>(null);
  const [initialLoading, setInitialLoading] = useState(true);
  const [initialError, setInitialError] = useState(false);
  const [refreshing, setRefreshing] = useState(false);
  const [loadingMore, setLoadingMore] = useState(false);
  const [listFailure, setListFailure] = useState<ListFailure>(null);
  const [accessDenied, setAccessDenied] = useState(false);
  const [expandedId, setExpandedId] = useState<string | null>(null);
  const [confirmState, setConfirmState] = useState<ConfirmState | null>(null);
  const [actionBusy, setActionBusy] = useState(false);
  const [actionError, setActionError] = useState<string | null>(null);
  const [suspendDays, setSuspendDays] = useState(1);
  const [emailSelected, setEmailSelected] = useState(false);
  const [cycleStatus, setCycleStatus] = useState<ModerationCycleStatusFilter>('open');
  const [emailStatus, setEmailStatus] = useState<ModerationEmailStatusFilter>('any');
  const [focusedCycle, setFocusedCycle] = useState<ModerationReportCycle | null>(null);
  const [resultNotice, setResultNotice] = useState<ResultNotice | null>(null);
  const [retryingEmailId, setRetryingEmailId] = useState<string | null>(null);
  const [retryError, setRetryError] = useState<string | null>(null);
  const requestSeq = useRef(0);

  const loadFirst = useCallback(
    async (mode: 'initial' | 'refresh') => {
      const requestId = ++requestSeq.current;
      if (mode === 'initial') {
        setInitialLoading(true);
        setInitialError(false);
      } else {
        setRefreshing(true);
        setListFailure(null);
      }

      try {
        const page = await api.getModerationReportCycles(null, { cycleStatus, emailStatus });
        if (requestId !== requestSeq.current) return;
        setCycles(page.rows);
        setNextCursor(page.nextCursor);
        setInitialError(false);
        setListFailure(null);
        setAccessDenied(false);
      } catch (error) {
        if (requestId !== requestSeq.current) return;
        if (isAccessDenied(error)) {
          setCycles([]);
          setNextCursor(null);
          setAccessDenied(true);
          return;
        }
        if (mode === 'initial') {
          setInitialError(true);
        } else {
          setListFailure('refresh');
        }
      } finally {
        if (requestId === requestSeq.current) {
          if (mode === 'initial') setInitialLoading(false);
          else setRefreshing(false);
        }
      }
    },
    [cycleStatus, emailStatus],
  );

  useEffect(() => {
    void loadFirst('initial');
    return () => {
      requestSeq.current += 1;
    };
  }, [loadFirst]);

  async function loadMore() {
    if (!nextCursor || initialLoading || refreshing || loadingMore) return;
    const requestId = ++requestSeq.current;
    setLoadingMore(true);
    setListFailure(null);

    try {
      const page = await api.getModerationReportCycles(nextCursor, { cycleStatus, emailStatus });
      if (requestId !== requestSeq.current) return;
      setCycles((previous) => {
        const seen = new Set(previous.map((cycle) => cycle.cycle_id));
        return [...previous, ...page.rows.filter((cycle) => !seen.has(cycle.cycle_id))];
      });
      setNextCursor(page.nextCursor);
    } catch (error) {
      if (requestId !== requestSeq.current) return;
      if (isAccessDenied(error)) {
        setCycles([]);
        setNextCursor(null);
        setAccessDenied(true);
        return;
      }
      setListFailure('loadMore');
    } finally {
      if (requestId === requestSeq.current) setLoadingMore(false);
    }
  }

  function changeCycleFilter(value: ModerationCycleStatusFilter) {
    setCycleStatus(value);
    setExpandedId(null);
    setFocusedCycle(null);
    setRetryError(null);
  }

  function changeEmailFilter(value: ModerationEmailStatusFilter) {
    setEmailStatus(value);
    setExpandedId(null);
    setFocusedCycle(null);
    setRetryError(null);
  }

  function requestAction(cycle: ModerationReportCycle, action: ModerationActionKind) {
    if (actionBusy) return;
    setActionError(null);
    if (action === 'suspend-user') setSuspendDays(1);
    setEmailSelected(false);
    setConfirmState({ cycle, action });
  }

  function cancelAction() {
    if (actionBusy) return;
    setConfirmState(null);
    setActionError(null);
    setEmailSelected(false);
  }

  async function confirmAction() {
    if (!confirmState || actionBusy) return;
    const { cycle, action } = confirmState;
    const emailForAction = hasEmailOption(action) ? emailSelected : false;
    setActionBusy(true);
    setActionError(null);
    try {
      if (action === 'dismiss') {
        await api.resolveModerationReportCycle(cycle.cycle_id, 'dismissed', emailForAction);
      } else if (action === 'actioned') {
        await api.resolveModerationReportCycle(cycle.cycle_id, 'actioned', emailForAction);
      } else if (action === 'hide-post' || action === 'restore-post') {
        if (cycle.target_kind === 'post') {
          await api.setModerationPostHidden(cycle.post.id, action === 'hide-post', emailForAction);
        }
      } else if (action === 'hide-message' || action === 'restore-message') {
        if (cycle.target_kind === 'message') {
          await api.setModerationMessageHidden(
            cycle.target_id,
            action === 'hide-message',
            emailForAction,
          );
        }
      } else if (action === 'suspend-user') {
        await api.suspendModerationUser(cycle.target_user_id, suspendDays, emailForAction);
      } else if (action === 'lift-suspension') {
        await api.liftModerationSuspension(cycle.target_user_id);
      } else if (action === 'ban-user') {
        await api.banModerationUser(cycle.target_user_id, emailForAction);
      } else if (action === 'unban-user') {
        await api.unbanModerationUser(cycle.target_user_id);
      } else if (action === 'warn-user') {
        await api.warnModerationUser(cycle.cycle_id);
      }
      const noticeMessage = resultNoticeMessage(action, cycle, emailForAction);
      setConfirmState(null);
      setEmailSelected(false);
      setActionError(null);
      setFocusedCycle(null);
      setResultNotice(
        noticeMessage ? { message: noticeMessage, cycleId: cycle.cycle_id } : null,
      );
      await loadFirst('refresh');
    } catch (error) {
      if (isAccessDenied(error)) {
        setConfirmState(null);
        setEmailSelected(false);
        setActionError(null);
        setCycles([]);
        setNextCursor(null);
        setAccessDenied(true);
        return;
      }
      setActionError(actionErrorMessage(error, action));
      if (isStaleActionError(error)) {
        void loadFirst('refresh');
      }
    } finally {
      setActionBusy(false);
    }
  }

  async function viewEmailStatus(cycleId: string) {
    setRetryError(null);
    try {
      const cycle = await api.getModerationReportCycle(cycleId);
      if (!cycle) {
        setRetryError('This report cycle is no longer available.');
        return;
      }
      setEmailStatus('attention');
      setFocusedCycle(cycle);
      setExpandedId(cycleId);
      setResultNotice(null);
    } catch (error) {
      if (isAccessDenied(error)) {
        setCycles([]);
        setNextCursor(null);
        setAccessDenied(true);
        return;
      }
      setRetryError('Could not load the email status. Try again.');
    }
  }

  async function retryEmail(emailId: string) {
    if (retryingEmailId) return;
    setRetryingEmailId(emailId);
    setRetryError(null);
    try {
      await api.retryModerationEmail(emailId);
      if (focusedCycle?.emails.some((email) => email.id === emailId)) {
        try {
          const updated = await api.getModerationReportCycle(focusedCycle.cycle_id);
          if (updated) setFocusedCycle(updated);
        } catch {
          // The list refresh below remains the authoritative fallback.
        }
      }
      await loadFirst('refresh');
    } catch (error) {
      if (isAccessDenied(error)) {
        setCycles([]);
        setNextCursor(null);
        setAccessDenied(true);
        return;
      }
      setRetryError(retryErrorMessage(error));
    } finally {
      setRetryingEmailId(null);
    }
  }

  if (accessDenied) return <NotFound />;

  const busy = initialLoading || refreshing || loadingMore || actionBusy;
  const copy = confirmState ? actionCopy(confirmState.action) : null;
  const defaultFilters = cycleStatus === 'open' && emailStatus === 'any';

  return (
    <>
      <div className="h-full overflow-y-auto bg-slate-100 text-slate-900">
        <div className="mx-auto max-w-6xl px-6 py-8">
          <header className="flex flex-wrap items-start justify-between gap-4 border-b border-slate-300 pb-5">
            <div>
              <p className="text-xs font-bold uppercase tracking-widest text-slate-500">
                Internal moderation
              </p>
              <h1 className="mt-1 text-2xl font-extrabold tracking-tight">Report inbox</h1>
              <p className="mt-1 text-sm text-slate-600">
                Report cycles, oldest first. Filter by cycle and email status.
              </p>
            </div>
            <button
              type="button"
              onClick={() => void loadFirst('refresh')}
              disabled={busy}
              className="rounded-lg border border-slate-300 bg-white px-4 py-2 text-sm font-semibold text-slate-800 hover:bg-slate-50 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-slate-700 disabled:cursor-not-allowed disabled:opacity-50"
            >
              {refreshing ? 'Refreshing…' : 'Refresh'}
            </button>
          </header>

          <div className="mt-4 flex flex-wrap items-end gap-4">
            <label className="block">
              <span className="mb-1 block text-xs font-bold uppercase tracking-wide text-slate-500">
                Cycle status
              </span>
              <select
                value={cycleStatus}
                disabled={busy}
                onChange={(event) =>
                  changeCycleFilter(event.target.value as ModerationCycleStatusFilter)
                }
                className="rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm text-slate-900 disabled:opacity-50"
              >
                <option value="open">Open</option>
                <option value="all">All</option>
                <option value="dismissed">Dismissed</option>
                <option value="actioned">Actioned</option>
              </select>
            </label>
            <label className="block">
              <span className="mb-1 block text-xs font-bold uppercase tracking-wide text-slate-500">
                Email status
              </span>
              <select
                value={emailStatus}
                disabled={busy}
                onChange={(event) =>
                  changeEmailFilter(event.target.value as ModerationEmailStatusFilter)
                }
                className="rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm text-slate-900 disabled:opacity-50"
              >
                <option value="any">Any</option>
                <option value="attention">Needs attention</option>
                <option value="failed">Failed</option>
                <option value="accepted">Accepted</option>
                <option value="none">No emails</option>
              </select>
            </label>
          </div>

          {listFailure && (
            <div
              role="alert"
              className="mt-4 flex flex-wrap items-center justify-between gap-3 rounded-lg border border-red-300 bg-red-50 px-4 py-3 text-sm text-red-900"
            >
              <span>Could not load the latest reports.</span>
              <button
                type="button"
                disabled={busy}
                onClick={() => {
                  if (listFailure === 'refresh') void loadFirst('refresh');
                  else void loadMore();
                }}
                className="rounded-md border border-red-300 bg-white px-3 py-1.5 text-xs font-bold text-red-900 hover:bg-red-100 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-red-800 disabled:opacity-50"
              >
                Retry
              </button>
            </div>
          )}

          {resultNotice && (
            <div
              role="status"
              className="mt-4 flex flex-wrap items-center justify-between gap-3 rounded-lg border border-emerald-300 bg-emerald-50 px-4 py-3 text-sm text-emerald-950"
            >
              <span>{resultNotice.message}</span>
              <button
                type="button"
                disabled={busy}
                onClick={() => void viewEmailStatus(resultNotice.cycleId)}
                className="rounded-md border border-emerald-300 bg-white px-3 py-1.5 text-xs font-bold text-emerald-950 hover:bg-emerald-100 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-emerald-800 disabled:opacity-50"
              >
                View email status
              </button>
            </div>
          )}

          {retryError && (
            <div
              role="alert"
              className="mt-4 rounded-lg border border-red-300 bg-red-50 px-4 py-3 text-sm text-red-900"
            >
              {retryError}
            </div>
          )}

          {focusedCycle && (
            <section className="mt-6" aria-label="Focused cycle">
              <div className="mb-2 flex items-center justify-between">
                <h2 className="text-sm font-bold uppercase tracking-wide text-slate-600">
                  Email status
                </h2>
                <button
                  type="button"
                  onClick={() => setFocusedCycle(null)}
                  className="rounded-md border border-slate-300 bg-white px-2.5 py-1 text-xs font-semibold text-slate-800 hover:bg-slate-50 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-slate-700"
                >
                  Close focused cycle
                </button>
              </div>
              <ul className="space-y-3">
                <ModerationCycleCard
                  cycle={focusedCycle}
                  expanded
                  actionsDisabled={busy}
                  onToggle={() => setFocusedCycle(null)}
                  onRequestAction={(action) => requestAction(focusedCycle, action)}
                  onRetryEmail={(emailId) => void retryEmail(emailId)}
                  retryingEmailId={retryingEmailId}
                />
              </ul>
            </section>
          )}

          {initialLoading ? (
            <div role="status" className="flex items-center gap-3 px-2 py-16 text-slate-600">
              <span className="h-5 w-5 animate-spin rounded-full border-2 border-slate-300 border-t-slate-700" />
              <span className="text-sm">Loading reports…</span>
            </div>
          ) : initialError ? (
            <div role="alert" className="mt-8 rounded-xl border border-red-300 bg-red-50 px-5 py-8 text-center">
              <p className="font-semibold text-red-900">Could not load reports.</p>
              <button
                type="button"
                onClick={() => void loadFirst('initial')}
                className="mt-4 rounded-lg border border-red-300 bg-white px-4 py-2 text-sm font-semibold text-red-900 hover:bg-red-100 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-red-800"
              >
                Retry
              </button>
            </div>
          ) : cycles.length === 0 ? (
            <div className="mt-8 rounded-xl border border-slate-200 bg-white px-5 py-16 text-center text-slate-600">
              <p className="font-semibold text-slate-800">
                {defaultFilters ? 'No open reports.' : 'No matching reports.'}
              </p>
              <p className="mt-1 text-sm">
                {defaultFilters
                  ? 'There are no open report cycles to review.'
                  : 'Try changing the filters or refreshing.'}
              </p>
            </div>
          ) : (
            <>
              <ul className="mt-6 space-y-3">
                {cycles.map((cycle) => (
                  <ModerationCycleCard
                    key={cycle.cycle_id}
                    cycle={cycle}
                    expanded={expandedId === cycle.cycle_id}
                    actionsDisabled={busy}
                    onToggle={() =>
                      setExpandedId((current) =>
                        current === cycle.cycle_id ? null : cycle.cycle_id,
                      )
                    }
                    onRequestAction={(action) => requestAction(cycle, action)}
                    onRetryEmail={(emailId) => void retryEmail(emailId)}
                    retryingEmailId={retryingEmailId}
                  />
                ))}
              </ul>
              {nextCursor && (
                <div className="mt-6 flex justify-center">
                  <button
                    type="button"
                    onClick={() => void loadMore()}
                    disabled={busy}
                    className="rounded-lg border border-slate-300 bg-white px-5 py-2.5 text-sm font-semibold text-slate-800 hover:bg-slate-50 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-slate-700 disabled:cursor-not-allowed disabled:opacity-50"
                  >
                    {loadingMore ? 'Loading…' : 'Load more'}
                  </button>
                </div>
              )}
            </>
          )}
        </div>
      </div>
      {confirmState && copy && (
        <ModerationConfirmDialog
          title={copy.title}
          description={copy.description}
          confirmLabel={copy.confirmLabel}
          busy={actionBusy}
          error={actionError}
          duration={
            confirmState.action === 'suspend-user'
              ? { days: suspendDays, onChange: setSuspendDays }
              : undefined
          }
          emailOption={
            hasEmailOption(confirmState.action)
              ? {
                  label: emailOptionLabel(confirmState.action, confirmState.cycle),
                  checked: emailSelected,
                  onChange: setEmailSelected,
                }
              : undefined
          }
          onConfirm={() => void confirmAction()}
          onCancel={cancelAction}
        />
      )}
    </>
  );
}
