import { useState } from 'react';
import { Navigate } from 'react-router-dom';
import { supabase } from '../lib/supabase/client';
import {
  clearPendingLogin,
  readPendingLogin,
  savePendingLogin,
} from '../lib/auth/pendingLogin';
import { useAuth } from '../app/AuthProvider';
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
  const { session, loading } = useAuth();
  const [initialPending] = useState(() => readPendingLogin(window.localStorage));
  const [email, setEmail] = useState(initialPending?.email ?? '');
  const [code, setCode] = useState('');
  const [step, setStep] = useState<'email' | 'code'>(initialPending ? 'code' : 'email');
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);

  if (loading) return null;
  if (session) return <Navigate to="/deck" replace />;

  async function sendCode() {
    setError(null);
    const trimmedEmail = email.trim();
    if (!trimmedEmail.includes('@')) {
      setError('Enter a valid email address.');
      return;
    }
    setBusy(true);
    const { error: err } = await supabase.auth.signInWithOtp({ email: trimmedEmail });
    setBusy(false);
    if (err) {
      setError('Could not send the code. Check the address and try again.');
    } else {
      savePendingLogin(window.localStorage, trimmedEmail);
      setEmail(trimmedEmail);
      setCode('');
      setStep('code');
    }
  }

  async function verify() {
    setError(null);
    const token = code.replace(/\D/g, '');
    if (token.length < 6) {
      setError('Enter the 6-digit code from the email.');
      return;
    }
    setBusy(true);
    const { error: err } = await supabase.auth.verifyOtp({ email: email.trim(), token, type: 'email' });
    setBusy(false);
    // On success onAuthStateChange flips the session and the guard above routes
    // to the deck, so there is nothing to do here.
    if (err) {
      setError('That code is wrong or has expired. Request a new one and try again.');
    } else {
      clearPendingLogin(window.localStorage);
    }
  }

  return (
    <div className="mx-auto flex h-full max-w-md flex-col items-center justify-center gap-4 bg-gradient-to-b from-teal-50 to-slate-50 px-7 text-center">
      <h1 className="text-[40px] font-extrabold tracking-tight">Plateia</h1>
      <p className="text-[17px] text-slate-500">the neighborhood square</p>
      <p className="max-w-[280px] text-[15px] text-slate-500">
        Post a small help request or offer. Swipe through what's around you. Talk when you're ready.
      </p>

      {step === 'code' ? (
        <div className="mt-2 flex w-full max-w-[320px] flex-col gap-3">
          <Banner kind="info">We emailed a code to {email}. Enter it below.</Banner>
          <TextField
            inputMode="numeric"
            autoComplete="one-time-code"
            maxLength={6}
            placeholder="6-digit code"
            value={code}
            onChange={(e) => setCode(e.target.value)}
          />
          <Button onClick={() => void verify()} disabled={busy}>
            {busy ? 'Checking…' : 'Sign in'}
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
            Use a different email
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
            placeholder="you@example.com"
            value={email}
            onChange={(e) => setEmail(e.target.value)}
          />
          <Button onClick={() => void sendCode()} disabled={busy}>
            {busy ? 'Sending…' : 'Email me a code'}
          </Button>
        </div>
      )}

      {error && <div className="w-full max-w-[320px]"><Banner kind="error">{error}</Banner></div>}
      <p className="text-xs text-slate-400">An account is required — no anonymous browsing.</p>
    </div>
  );
}
