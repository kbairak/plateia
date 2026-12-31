import { Link } from 'react-router-dom';
import { useTranslation } from 'react-i18next';

export default function NotFound() {
  const { t } = useTranslation();
  return (
    <div className="mx-auto flex h-full max-w-md flex-col items-center justify-center gap-3 bg-slate-50 px-7 text-center">
      <h1 className="text-2xl font-extrabold">{t('notFound.title')}</h1>
      <p className="text-sm text-slate-500">{t('notFound.body')}</p>
      <Link to="/deck" className="font-semibold text-teal-700">
        {t('notFound.back')}
      </Link>
    </div>
  );
}
