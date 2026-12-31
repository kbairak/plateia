import { Link } from 'react-router-dom';
import { useTranslation } from 'react-i18next';

export default function Offline() {
  const { t } = useTranslation();
  return (
    <div className="mx-auto flex h-full max-w-md flex-col items-center justify-center gap-3 bg-slate-50 px-7 text-center">
      <h1 className="text-2xl font-extrabold">{t('offline.title')}</h1>
      <p className="max-w-xs text-sm text-slate-500">
        {t('offline.body')}
      </p>
      <Link to="/deck" className="font-semibold text-teal-700">
        {t('offline.back')}
      </Link>
    </div>
  );
}
