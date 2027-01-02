import { useState } from 'react';
import { useTranslation } from 'react-i18next';
import { Navigate } from 'react-router-dom';
import { supabase } from '../lib/supabase/client';
import {
  clearPendingLogin,
  readPendingLogin,
  savePendingLogin,
} from '../lib/auth/pendingLogin';
import { useAuth } from '../app/AuthProvider';
import { devLoginEnabled } from '../lib/auth/devLogin';
import { DEV_LOGIN_ERROR, DEV_LOGIN_HINT, DEV_SIGN_IN_LABEL } from '../dev/devCopy';
import { Banner, Button, TextField } from '../components/ui';

/**
 * Sign-in is deliberately **email-code only**.
 *
 * A magic *link* opens whichever app handles links — on iOS that is Safari, not
 * an installed PWA — which breaks both the PKCE verifier (it lives in the context
 * that requested the link) and the stored session (it lands in the wrong one).
 * Google OAuth has the same shape.
 *
 * Both are deferred, not dropped: the **Capacitor + app-store** build registers
 * real deep links, so link-based and OAuth sign-in can return to the context that
 * asked for them. Re-introduce them here then. See DESIGN.md → "Deferred".
 */
export default function Login() {
  const { t, i18n } = useTranslation();
  const { session, loading, standing } = useAuth();
  const legalBaseUrl = i18n.language?.startsWith('el')
    ? 'https://getplateia.com/el'
    : 'https://getplateia.com';
  const [initialPending] = useState(() => readPendingLogin(window.localStorage));
  const [email, setEmail] = useState(initialPending?.email ?? '');
  const [code, setCode] = useState('');
  const [step, setStep] = useState<'email' | 'code'>(initialPending ? 'code' : 'email');
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);

  if (loading) return null;
  if (session) {
    return (
      <Navigate
        to={standing && standing.standing !== 'active' ? '/account-blocked' : '/deck'}
        replace
      />
    );
  }

  async function sendCode() {
    setError(null);
    const trimmedEmail = email.trim();
    if (!trimmedEmail.includes('@')) {
      setError(t('login.errorInvalidEmail'));
      return;
    }
    setBusy(true);
    const { error: err } = await supabase.auth.signInWithOtp({ email: trimmedEmail });
    setBusy(false);
    if (err) {
      setError(t('login.errorSendCode'));
    } else {
      savePendingLogin(window.localStorage, trimmedEmail);
      setEmail(trimmedEmail);
      setCode('');
      setStep('code');
    }
  }

  async function devSignIn() {
    setError(null);
    const trimmedEmail = email.trim();
    if (!trimmedEmail.includes('@')) {
      setError(t('login.errorInvalidEmail'));
      return;
    }
    setBusy(true);
    try {
      const response = await fetch('/__dev-login', {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({ email: trimmedEmail }),
      });
      const payload = (await response.json().catch(() => null)) as {
        token_hash?: unknown;
        verification_type?: unknown;
      } | null;
      const tokenType =
        payload?.verification_type === 'signup'
          ? 'signup'
          : payload?.verification_type === 'magiclink'
            ? 'magiclink'
            : null;
      if (!response.ok || typeof payload?.token_hash !== 'string' || !tokenType) {
        throw new Error('dev_login_failed');
      }
      const { error: err } = await supabase.auth.verifyOtp({
        token_hash: payload.token_hash,
        type: tokenType,
      });
      if (err) throw err;
      clearPendingLogin(window.localStorage);
    } catch {
      setError(DEV_LOGIN_ERROR);
    } finally {
      setBusy(false);
    }
  }

  async function verify() {
    setError(null);
    const token = code.replace(/\D/g, '');
    if (token.length < 6) {
      setError(t('login.errorCodeFormat'));
      return;
    }
    setBusy(true);
    const { error: err } = await supabase.auth.verifyOtp({ email: email.trim(), token, type: 'email' });
    setBusy(false);
    // On success onAuthStateChange flips the session and the guard above routes
    // to the deck, so there is nothing to do here.
    if (err) {
      setError(t('login.errorCodeInvalid'));
    } else {
      clearPendingLogin(window.localStorage);
    }
  }

  return (
    <div className="mx-auto flex h-full max-w-md flex-col items-center justify-center gap-4 bg-gradient-to-b from-teal-50 to-slate-50 px-7 text-center">
      <h1 className="text-[40px] font-extrabold tracking-tight">Plateia</h1>
      <p className="text-[17px] text-slate-500">{t('login.tagline')}</p>
      <p className="max-w-[280px] text-[15px] text-slate-500">
        {t('login.intro')}
      </p>

      {step === 'code' ? (
        <div className="mt-2 flex w-full max-w-[320px] flex-col gap-3">
          <Banner kind="info">{t('login.codeSent', { email })}</Banner>
          <TextField
            inputMode="numeric"
            autoComplete="one-time-code"
            maxLength={6}
            placeholder={t('login.codePlaceholder')}
            value={code}
            onChange={(e) => setCode(e.target.value)}
          />
          <Button onClick={() => void verify()} disabled={busy}>
            {busy ? t('login.checking') : t('login.signIn')}
          </Button>
          <button
            type="button"
            className="text-xs font-semibold text-teal-700"
            onClick={() => {
              clearPendingLogin(window.localStorage);
              setStep('email');
              setCode('');
              setError(null);
            }}
          >
            {t('login.differentEmail')}
          </button>
        </div>
      ) : (
        <div className="mt-2 flex w-full max-w-[320px] flex-col gap-3">
          <TextField
            type="email"
            inputMode="email"
            autoComplete="email"
            autoCapitalize="none"
            autoCorrect="off"
            spellCheck={false}
            placeholder={t('login.emailPlaceholder')}
            value={email}
            onChange={(e) => setEmail(e.target.value)}
          />
          <Button onClick={() => void sendCode()} disabled={busy}>
            {busy ? t('login.sending') : t('login.sendCode')}
          </Button>
          {devLoginEnabled && (
            <>
              <Button variant="ghost" onClick={() => void devSignIn()} disabled={busy}>
                {DEV_SIGN_IN_LABEL}
              </Button>
              <p className="text-xs text-slate-400">{DEV_LOGIN_HINT}</p>
            </>
          )}
        </div>
      )}

      {error && <div className="w-full max-w-[320px]"><Banner kind="error">{error}</Banner></div>}
      <p className="max-w-[320px] text-xs leading-relaxed text-slate-400">
        {t('login.legalAgreePrefix')}{' '}
        <a
          className="font-semibold text-teal-700 underline underline-offset-2"
          href={`${legalBaseUrl}/terms`}
          target="_blank"
          rel="noopener noreferrer"
        >
          {t('login.termsLink')}
        </a>{' '}
        {t('login.legalAgreeSuffix')}{' '}
        <a
          className="font-semibold text-teal-700 underline underline-offset-2"
          href={`${legalBaseUrl}/privacy`}
          target="_blank"
          rel="noopener noreferrer"
        >
          {t('login.privacyNotice')}
        </a>
        .
      </p>
      <p className="text-xs text-slate-400">{t('login.accountRequired')}</p>
    </div>
  );
}
