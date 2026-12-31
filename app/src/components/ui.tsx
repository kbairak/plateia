import { useEffect, type ReactNode } from 'react';
import { useTranslation } from 'react-i18next';

export function Splash({ label }: { label?: string }) {
  const { t } = useTranslation();
  const text = label ?? t('common.loading');
  return (
    <div className="flex h-full min-h-[60vh] items-center justify-center text-slate-500">
      <div className="flex flex-col items-center gap-3">
        <div className="h-6 w-6 animate-spin rounded-full border-2 border-slate-300 border-t-teal-700" />
        <span className="text-sm">{text}</span>
      </div>
    </div>
  );
}

type ButtonProps = React.ButtonHTMLAttributes<HTMLButtonElement> & {
  variant?: 'primary' | 'ghost' | 'danger';
  size?: 'md' | 'sm';
};

export function Button({ variant = 'primary', size = 'md', className = '', ...rest }: ButtonProps) {
  const base = 'inline-flex items-center justify-center rounded-xl font-semibold transition active:scale-[.99] disabled:opacity-50 disabled:active:scale-100';
  const sizes = { md: 'px-4 py-3 text-[15px]', sm: 'px-3 py-2 text-[13px]' };
  const variants = {
    primary: 'bg-teal-700 text-white hover:bg-teal-800',
    ghost: 'border border-slate-200 bg-white text-slate-900 hover:bg-slate-50',
    danger: 'bg-red-700 text-white hover:bg-red-800',
  };
  return <button className={`${base} ${sizes[size]} ${variants[variant]} ${className}`} {...rest} />;
}

export function TextField({ label, className = '', ...rest }: React.InputHTMLAttributes<HTMLInputElement> & { label?: string }) {
  return (
    <label className="block">
      {label && <span className="mb-1.5 block text-[13px] font-bold text-slate-700">{label}</span>}
      <input
        className={`w-full rounded-xl border border-slate-200 bg-white px-3 py-3 text-[15px] outline-none focus:border-teal-600 ${className}`}
        {...rest}
      />
    </label>
  );
}

export function TextArea({
  label,
  value,
  maxLength,
  className = '',
  ...rest
}: React.TextareaHTMLAttributes<HTMLTextAreaElement> & { label?: string }) {
  const length = typeof value === 'string' ? value.length : 0;
  return (
    <label className="block">
      {label && <span className="mb-1.5 block text-[13px] font-bold text-slate-700">{label}</span>}
      <textarea
        value={value}
        maxLength={maxLength}
        className={`min-h-[120px] w-full resize-y rounded-xl border border-slate-200 bg-white px-3 py-3 text-[15px] outline-none focus:border-teal-600 ${className}`}
        {...rest}
      />
      {typeof maxLength === 'number' && (
        <span className={`mt-1 block text-right text-xs ${length >= maxLength ? 'text-red-600' : 'text-slate-400'}`}>
          {length}/{maxLength}
        </span>
      )}
    </label>
  );
}

export function Chip({
  active = false,
  className = '',
  ...rest
}: React.ButtonHTMLAttributes<HTMLButtonElement> & { active?: boolean }) {
  return (
    <button
      type="button"
      className={`rounded-full border px-3 py-1.5 text-[13px] font-semibold ${
        active ? 'border-teal-700 bg-teal-700 text-white' : 'border-slate-200 bg-white text-slate-700'
      } ${className}`}
      {...rest}
    />
  );
}

export function Segmented<T extends string>({
  options,
  value,
  onChange,
  className = '',
}: {
  options: Array<{ value: T; label: string; disabled?: boolean }>;
  value: T;
  onChange: (value: T) => void;
  className?: string;
}) {
  return (
    <div className={`inline-flex gap-0.5 rounded-xl bg-slate-200/70 p-0.5 ${className}`}>
      {options.map((option) => (
        <button
          key={option.value}
          type="button"
          disabled={option.disabled}
          onClick={() => onChange(option.value)}
          className={`rounded-[10px] px-2.5 py-1.5 text-[12px] font-semibold ${
            value === option.value ? 'bg-white text-slate-900 shadow-sm' : 'text-slate-500'
          } disabled:opacity-40`}
        >
          {option.label}
        </button>
      ))}
    </div>
  );
}

export function Toggle({
  checked,
  onChange,
  label,
  disabled = false,
}: {
  checked: boolean;
  onChange: (v: boolean) => void;
  label: string;
  disabled?: boolean;
}) {
  return (
    <button
      type="button"
      aria-pressed={checked}
      disabled={disabled}
      onClick={() => onChange(!checked)}
      className={`rounded-full border px-3 py-1.5 text-[13px] font-semibold disabled:opacity-50 ${
        checked ? 'border-teal-700 bg-teal-700 text-white' : 'border-slate-200 bg-white text-slate-700'
      }`}
    >
      {label}
    </button>
  );
}

export function Badge({ children, className = '' }: { children: ReactNode; className?: string }) {
  return (
    <span className={`inline-flex items-center rounded-full bg-slate-100 px-2 py-0.5 text-[11px] font-bold text-slate-600 ${className}`}>
      {children}
    </span>
  );
}

export function EmptyState({ title, hint, children }: { title: string; hint?: string; children?: ReactNode }) {
  return (
    <div className="px-6 py-16 text-center text-slate-500">
      <p className="mb-2 text-[15px] font-semibold text-slate-700">{title}</p>
      {hint && <p className="mx-auto max-w-xs text-sm">{hint}</p>}
      {children && <div className="mt-4 flex justify-center gap-2">{children}</div>}
    </div>
  );
}

export function Banner({
  kind = 'info',
  children,
  onClose,
}: {
  kind?: 'info' | 'error';
  children: ReactNode;
  onClose?: () => void;
}) {
  const styles =
    kind === 'error' ? 'bg-red-50 text-red-800 border-red-200' : 'bg-amber-50 text-amber-900 border-amber-200';
  return (
    <div className={`flex items-start gap-2 rounded-xl border px-3 py-2 text-sm ${styles}`}>
      <div className="flex-1">{children}</div>
      {onClose && (
        <button type="button" onClick={onClose} className="font-bold opacity-60">
          ✕
        </button>
      )}
    </div>
  );
}

export function Sheet({ open, onClose, children }: { open: boolean; onClose: () => void; children: ReactNode }) {
  useEffect(() => {
    if (!open) return;
    const onKey = (e: KeyboardEvent) => {
      if (e.key === 'Escape') onClose();
    };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, [open, onClose]);

  if (!open) return null;
  return (
    <div
      className="fixed inset-0 z-40 flex items-end justify-center bg-slate-900/45"
      onClick={(e) => {
        if (e.target === e.currentTarget) onClose();
      }}
      role="dialog"
      aria-modal="true"
    >
      <div className="max-h-[88%] w-full max-w-md overflow-auto rounded-t-2xl bg-white p-4">{children}</div>
    </div>
  );
}

export function RelativeTime({ iso }: { iso: string }) {
  const { i18n } = useTranslation();
  return <time dateTime={iso}>{new Date(iso).toLocaleString(i18n.language)}</time>;
}

/** "Load more" control for keyset-paginated lists. Renders nothing when done. */
export function LoadMore({ hasMore, loading, onClick }: { hasMore: boolean; loading: boolean; onClick: () => void }) {
  const { t } = useTranslation();
  if (!hasMore) return null;
  return (
    <div className="p-4">
      <Button variant="ghost" className="w-full" disabled={loading} onClick={onClick}>
        {loading ? t('common.loading') : t('common.loadMore')}
      </Button>
    </div>
  );
}
