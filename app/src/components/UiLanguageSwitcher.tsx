import { enabledLocales } from '../i18n';
import { useTranslation } from 'react-i18next';

export function UiLanguageSwitcher({
  value,
  onChange,
  disabled = false,
}: {
  value: string;
  onChange: (next: string) => void;
  disabled?: boolean;
}) {
  const { t } = useTranslation();
  return (
    <div className="flex flex-wrap gap-2" role="group" aria-label={t('settings.uiLanguage')}>
      {enabledLocales.map((code) => (
        <button
          key={code}
          type="button"
          aria-pressed={value === code}
          disabled={disabled}
          onClick={() => onChange(code)}
          className={`rounded-full border px-3 py-1.5 text-[13px] font-semibold disabled:opacity-50 ${
            value === code
              ? 'border-teal-700 bg-teal-700 text-white'
              : 'border-slate-200 bg-white text-slate-700'
          }`}
        >
          {t(`language.${code}`)}
        </button>
      ))}
    </div>
  );
}
