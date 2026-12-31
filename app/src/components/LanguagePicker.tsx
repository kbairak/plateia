import { useMemo, useState } from 'react';
import { useTranslation } from 'react-i18next';
import { Sheet } from './ui';
import { languageSummary, searchLanguages } from '../lib/domain/languages';

/** Searchable multi-select over the full ISO 639-1 list. `null` = any language. */
export function LanguagePicker({
  value,
  onChange,
  label,
}: {
  value: string[] | null;
  onChange: (next: string[] | null) => void;
  label?: string;
}) {
  const { t } = useTranslation();
  const accessibleLabel = label ?? t('languages.label');
  const [open, setOpen] = useState(false);
  const [query, setQuery] = useState('');
  const options = useMemo(() => searchLanguages(query), [query]);

  function toggle(code: string, checked: boolean) {
    const set = new Set(value ?? []);
    if (checked) set.add(code);
    else set.delete(code);
    onChange(set.size ? [...set] : null);
  }

  return (
    <>
      <button
        type="button"
        onClick={() => setOpen(true)}
        aria-label={accessibleLabel}
        className="flex w-full items-center gap-2 rounded-xl border border-slate-200 bg-white px-3 py-3 text-left text-[15px]"
      >
        <span className="flex-1 truncate">{languageSummary(value, t)}</span>
        <span className="text-slate-400">▾</span>
      </button>

      <Sheet open={open} onClose={() => setOpen(false)}>
        <h3 className="mb-1 text-base font-bold">{t('languages.label')}</h3>
        <p className="mb-3 text-xs text-slate-500">{t('languages.hint')}</p>
        <input
          value={query}
          onChange={(e) => setQuery(e.target.value)}
          placeholder={t('languages.searchPlaceholder')}
          className="mb-3 w-full rounded-xl border border-slate-200 px-3 py-2.5 text-[15px] outline-none focus:border-teal-600"
        />
        <button
          type="button"
          onClick={() => onChange(null)}
          className={`mb-2 rounded-full border px-3 py-1.5 text-[13px] font-semibold ${
            !value ? 'border-teal-700 bg-teal-700 text-white' : 'border-slate-200 bg-white text-slate-700'
          }`}
        >
          {t('languages.any')}
        </button>
        <div className="max-h-72 overflow-auto">
          {options.map((option) => {
            const checked = !!value?.includes(option.code);
            return (
              <label key={option.code} className="flex cursor-pointer items-center gap-3 border-b border-slate-100 px-1 py-2">
                <input
                  type="checkbox"
                  checked={checked}
                  onChange={(e) => toggle(option.code, e.target.checked)}
                  className="h-4 w-4 accent-teal-700"
                />
                <span className="flex-1 text-[15px]">{option.name}</span>
                <span className="text-xs text-slate-400">{option.code}</span>
              </label>
            );
          })}
          {options.length === 0 && <p className="py-6 text-center text-sm text-slate-400">{t('languages.noMatches')}</p>}
        </div>
      </Sheet>
    </>
  );
}
