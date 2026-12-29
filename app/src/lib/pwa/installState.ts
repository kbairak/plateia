import { isStandaloneMode, type DisplayModeMatches } from './installPrompt';

export function readDisplayMode(): DisplayModeMatches {
  return {
    standalone: window.matchMedia('(display-mode: standalone)').matches,
    minimalUi: window.matchMedia('(display-mode: minimal-ui)').matches,
    fullscreen: window.matchMedia('(display-mode: fullscreen)').matches,
    windowControlsOverlay: window.matchMedia('(display-mode: window-controls-overlay)').matches,
  };
}

export function isInstalledPwa(): boolean {
  const iosStandalone = Boolean((navigator as Navigator & { standalone?: boolean }).standalone);
  return isStandaloneMode(readDisplayMode(), iosStandalone);
}
