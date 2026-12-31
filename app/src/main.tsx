import { StrictMode } from 'react';
import { createRoot } from 'react-dom/client';
import { RouterProvider } from 'react-router-dom';
import { registerSW } from 'virtual:pwa-register';
import { AuthProvider } from './app/AuthProvider';
import { LocaleProvider } from './app/LocaleProvider';
import { router } from './app/router';
import { initAppI18n } from './i18n/bootstrap';
import { syncAppViewport } from './lib/pwa/viewport';
import './index.css';

registerSW({ immediate: true });
initAppI18n();
syncAppViewport();

createRoot(document.getElementById('root')!).render(
  <StrictMode>
    <AuthProvider>
      <LocaleProvider>
        <RouterProvider router={router} />
      </LocaleProvider>
    </AuthProvider>
  </StrictMode>,
);
