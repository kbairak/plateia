import { useEffect } from 'react';
import { useTranslation } from 'react-i18next';
import { useNavigate } from 'react-router-dom';
import { useAuth } from '../app/AuthProvider';
import { Splash } from '../components/ui';

/**
 * Supabase JS exchanges the PKCE code automatically (detectSessionInUrl), so
 * this route simply waits for the session then routes onward.
 */
export default function AuthCallback() {
  const { t } = useTranslation();
  const { loading, session, profile } = useAuth();
  const navigate = useNavigate();

  useEffect(() => {
    if (loading) return;
    if (!session) navigate('/login', { replace: true });
    else if (!profile) navigate('/onboarding', { replace: true });
    else navigate('/deck', { replace: true });
  }, [loading, session, profile, navigate]);

  return <Splash label={t('auth.signingIn')} />;
}
