import { useEffect, useId, useRef } from 'react';

export type ModerationActionKind =
  | 'dismiss'
  | 'actioned'
  | 'hide-post'
  | 'restore-post'
  | 'hide-message'
  | 'restore-message'
  | 'suspend-user'
  | 'lift-suspension'
  | 'ban-user'
  | 'unban-user'
  | 'warn-user';

export function ModerationConfirmDialog({
  title,
  description,
  confirmLabel,
  busy,
  error,
  duration,
  emailOption,
  onConfirm,
  onCancel,
}: {
  title: string;
  description: string;
  confirmLabel: string;
  busy: boolean;
  error: string | null;
  duration?: { days: number; onChange: (days: number) => void };
  emailOption?: { label: string; checked: boolean; onChange: (checked: boolean) => void };
  onConfirm: () => void;
  onCancel: () => void;
}) {
  const titleId = useId();
  const descriptionId = useId();
  const cancelRef = useRef<HTMLButtonElement>(null);

  useEffect(() => {
    cancelRef.current?.focus();
  }, []);

  useEffect(() => {
    function onKeyDown(event: KeyboardEvent) {
      if (event.key === 'Escape' && !busy) onCancel();
    }
    window.addEventListener('keydown', onKeyDown);
    return () => window.removeEventListener('keydown', onKeyDown);
  }, [busy, onCancel]);

  return (
    <div
      className="fixed inset-0 z-50 flex items-center justify-center bg-slate-900/50 p-4"
      onClick={(event) => {
        if (event.target === event.currentTarget && !busy) onCancel();
      }}
    >
      <div
        role="dialog"
        aria-modal="true"
        aria-labelledby={titleId}
        aria-describedby={descriptionId}
        className="w-full max-w-lg rounded-xl border border-slate-300 bg-white p-6 shadow-xl"
      >
        <h2 id={titleId} className="text-lg font-bold text-slate-900">
          {title}
        </h2>
        <p id={descriptionId} className="mt-2 text-sm leading-relaxed text-slate-600">
          {description}
        </p>
        {duration && (
          <label className="mt-4 block">
            <span className="mb-1 block text-sm font-semibold text-slate-800">
              Suspension length
            </span>
            <select
              aria-label="Suspension length"
              value={duration.days}
              disabled={busy}
              onChange={(event) => duration.onChange(Number(event.target.value))}
              className="rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm text-slate-900 disabled:opacity-50"
            >
              {Array.from({ length: 30 }, (_, index) => index + 1).map((day) => (
                <option key={day} value={day}>
                  {day} {day === 1 ? 'day' : 'days'}
                </option>
              ))}
            </select>
          </label>
        )}
        {emailOption && (
          <label className="mt-4 flex items-start gap-2 text-sm text-slate-800">
            <input
              type="checkbox"
              checked={emailOption.checked}
              disabled={busy}
              onChange={(event) => emailOption.onChange(event.target.checked)}
              className="mt-0.5 h-4 w-4 rounded border-slate-400 text-slate-900 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-slate-700 disabled:opacity-50"
            />
            <span>{emailOption.label}</span>
          </label>
        )}
        {error && (
          <div
            role="alert"
            className="mt-4 rounded-lg border border-red-300 bg-red-50 px-3 py-2 text-sm text-red-900"
          >
            {error}
          </div>
        )}
        <div className="mt-6 flex justify-end gap-2">
          <button
            ref={cancelRef}
            type="button"
            disabled={busy}
            onClick={onCancel}
            className="rounded-lg border border-slate-300 bg-white px-4 py-2 text-sm font-semibold text-slate-800 hover:bg-slate-50 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-slate-700 disabled:cursor-not-allowed disabled:opacity-50"
          >
            Cancel
          </button>
          <button
            type="button"
            disabled={busy}
            onClick={onConfirm}
            className="rounded-lg bg-slate-900 px-4 py-2 text-sm font-semibold text-white hover:bg-slate-800 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-slate-900 disabled:cursor-not-allowed disabled:opacity-50"
          >
            {busy ? 'Working…' : confirmLabel}
          </button>
        </div>
      </div>
    </div>
  );
}
