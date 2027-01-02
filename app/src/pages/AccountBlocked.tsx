import { useState } from 'react';
import { useTranslation } from 'react-i18next';
import { useAuth } from '../app/AuthProvider';
import { api } from '../lib/api';
import { Banner, Button, Sheet } from '../components/ui';

export default function AccountBlocked() {
  const { t, i18n } = useTranslation();
  const { standing, refreshStanding, signOut } = useAuth();
  const [checking, setChecking] = useState(false);
  const [checkError, setCheckError] = useState(false);
  const [deleteOpen, setDeleteOpen] = useState(false);
  const [deleteBusy, setDeleteBusy] = useState(false);
  const [deleteError, setDeleteError] = useState<string | null>(null);

  if (!standing || standing.standing === 'active') return null;

  const suspended = standing.standing === 'suspended';
  const language = i18n.language?.startsWith('el') ? 'el-GR' : 'en-US';
  const expiry = standing.suspended_until
    ? new Intl.DateTimeFormat(language, { dateStyle: 'medium', timeStyle: 'short' }).format(
        new Date(standing.suspended_until),
      )
    : null;

  async function checkAccess() {
    setChecking(true);
    setCheckError(false);
    try {
      await refreshStanding();
    } catch {
      setCheckError(true);
    } finally {
      setChecking(false);
    }
  }

  function closeDeletePopup() {
    if (deleteBusy) return;
    setDeleteOpen(false);
    setDeleteError(null);
  }

  async function deleteAccount() {
    setDeleteBusy(true);
    setDeleteError(null);
    try {
      await api.deleteMyAccount();
      setDeleteOpen(false);
      await signOut();
    } catch {
      setDeleteError(t('settings.deleteError'));
    } finally {
      setDeleteBusy(false);
    }
  }

  return (
    <div className="mx-auto flex h-full max-w-md flex-col items-center justify-center gap-4 bg-slate-50 px-7 text-center">
      <h1 className="text-2xl font-extrabold">
        {suspended ? t('accountBlocked.suspendedTitle') : t('accountBlocked.bannedTitle')}
      </h1>
      <p className="text-sm leading-relaxed text-slate-600">
        {suspended
          ? expiry
            ? t('accountBlocked.suspendedBody', { date: expiry })
            : t('accountBlocked.suspendedBodyNoDate')
          : t('accountBlocked.bannedBody')}
      </p>

      {checkError && (
        <div className="w-full">
          <Banner kind="error">{t('accountBlocked.checkError')}</Banner>
        </div>
      )}

      <div className="flex w-full max-w-[280px] flex-col gap-2">
        <Button disabled={checking} onClick={() => void checkAccess()}>
          {checking ? t('accountBlocked.checking') : t('accountBlocked.checkAccess')}
        </Button>
        <Button variant="ghost" onClick={() => void signOut()}>
          {t('settings.signOut')}
        </Button>
      </div>

      <div className="w-full max-w-[280px] border-t border-slate-200 pt-4">
        <Button variant="danger" className="w-full" onClick={() => setDeleteOpen(true)}>
          {t('settings.deleteAccount')}
        </Button>
      </div>

      <Sheet open={deleteOpen} onClose={closeDeletePopup}>
        <h3 className="mb-1 text-base font-bold">{t('settings.deleteTitle')}</h3>
        <p className="mb-4 text-sm leading-relaxed text-slate-600">{t('settings.deleteBody')}</p>
        {deleteError && (
          <div className="mb-3">
            <Banner kind="error" onClose={() => setDeleteError(null)}>
              {deleteError}
            </Banner>
          </div>
        )}
        <div className="flex flex-col gap-2">
          <Button
            variant="danger"
            className="w-full"
            disabled={deleteBusy}
            onClick={() => void deleteAccount()}
          >
            {deleteBusy ? t('settings.deleting') : t('settings.deleteButton')}
          </Button>
          <Button variant="ghost" className="w-full" disabled={deleteBusy} onClick={closeDeletePopup}>
            {t('common.cancel')}
          </Button>
        </div>
      </Sheet>
    </div>
  );
}
