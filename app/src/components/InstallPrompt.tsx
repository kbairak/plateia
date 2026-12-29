import { useEffect, useState } from 'react';
import { Button, Sheet } from './ui';
import {
  INSTALL_PROMPT_DISMISSED_KEY,
  detectPlatform,
  getInstallInstructions,
  isMobileDevice,
  isStandaloneMode,
  readDismissedAt,
  shouldShowInstallPrompt,
  type DisplayModeMatches,
  type InstallPromptPlatform,
} from '../lib/pwa/installPrompt';

function readDisplayMode(): DisplayModeMatches {
  return {
    standalone: window.matchMedia('(display-mode: standalone)').matches,
    minimalUi: window.matchMedia('(display-mode: minimal-ui)').matches,
    fullscreen: window.matchMedia('(display-mode: fullscreen)').matches,
    windowControlsOverlay: window.matchMedia('(display-mode: window-controls-overlay)').matches,
  };
}

function isInstalled(): boolean {
  const iosStandalone = Boolean((navigator as Navigator & { standalone?: boolean }).standalone);
  return isStandaloneMode(readDisplayMode(), iosStandalone);
}

/**
 * One-time prompt for mobile browser users who have not installed the PWA.
 * Dismissal stores a timestamp in localStorage so the rule can gain a cooldown
 * later without migrating the stored value.
 */
export function InstallPrompt() {
  const [open, setOpen] = useState(false);
  const [platform, setPlatform] = useState<InstallPromptPlatform>('android');

  useEffect(() => {
    const device = {
      userAgent: navigator.userAgent,
      userAgentData: (navigator as Navigator & { userAgentData?: { mobile?: boolean } }).userAgentData,
      maxTouchPoints: navigator.maxTouchPoints,
    };
    const mobile = isMobileDevice(device);
    const dismissedAt = readDismissedAt(window.localStorage);
    if (!shouldShowInstallPrompt({ mobile, installed: isInstalled(), dismissedAt })) return;

    setPlatform(detectPlatform(device));
    setOpen(true);

    const dismiss = () => {
      window.localStorage.setItem(INSTALL_PROMPT_DISMISSED_KEY, String(Date.now()));
      setOpen(false);
    };

    const queries = [
      window.matchMedia('(display-mode: standalone)'),
      window.matchMedia('(display-mode: minimal-ui)'),
      window.matchMedia('(display-mode: fullscreen)'),
      window.matchMedia('(display-mode: window-controls-overlay)'),
    ];
    const onDisplayModeChange = () => {
      if (isInstalled()) dismiss();
    };
    for (const query of queries) query.addEventListener('change', onDisplayModeChange);
    window.addEventListener('appinstalled', dismiss);

    return () => {
      for (const query of queries) query.removeEventListener('change', onDisplayModeChange);
      window.removeEventListener('appinstalled', dismiss);
    };
  }, []);

  function dismiss() {
    window.localStorage.setItem(INSTALL_PROMPT_DISMISSED_KEY, String(Date.now()));
    setOpen(false);
  }

  const steps = getInstallInstructions(platform);

  return (
    <Sheet open={open} onClose={dismiss}>
      <h3 className="mb-1 text-base font-bold">Install Plateia</h3>
      <p className="mb-3 text-sm text-slate-500">
        Add Plateia to your home screen for quicker access.
      </p>
      <ol className="mb-4 list-decimal space-y-1.5 pl-5 text-sm leading-relaxed text-slate-700">
        {steps.map((step) => (
          <li key={step}>{step}</li>
        ))}
      </ol>
      <Button className="w-full" onClick={dismiss}>
        Got it
      </Button>
    </Sheet>
  );
}
