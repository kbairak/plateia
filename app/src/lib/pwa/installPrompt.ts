export const INSTALL_PROMPT_DISMISSED_KEY = 'plateia.installPrompt.dismissedAt';

export interface DeviceLike {
  userAgent: string;
  userAgentData?: { mobile?: boolean };
  maxTouchPoints?: number;
}

export interface DisplayModeMatches {
  standalone: boolean;
  minimalUi: boolean;
  fullscreen: boolean;
  windowControlsOverlay: boolean;
}

export type InstallPromptPlatform = 'ios' | 'android';

export function isMobileDevice({
  userAgent,
  userAgentData,
  maxTouchPoints = 0,
}: DeviceLike): boolean {
  if (userAgentData?.mobile === true) return true;
  if (/Android|iPhone|iPad|iPod/i.test(userAgent)) return true;
  // iPadOS reports a desktop Macintosh UA but has touch points.
  return /Macintosh/i.test(userAgent) && maxTouchPoints > 1;
}

export function isIOSDevice({ userAgent, maxTouchPoints = 0 }: DeviceLike): boolean {
  return /iPhone|iPad|iPod/i.test(userAgent) || (/Macintosh/i.test(userAgent) && maxTouchPoints > 1);
}

export function isStandaloneMode(
  displayMode: DisplayModeMatches,
  iosStandalone: boolean,
): boolean {
  return (
    iosStandalone ||
    displayMode.standalone ||
    displayMode.minimalUi ||
    displayMode.fullscreen ||
    displayMode.windowControlsOverlay
  );
}

export function readDismissedAt(storage: Pick<Storage, 'getItem'>): number | null {
  const raw = storage.getItem(INSTALL_PROMPT_DISMISSED_KEY);
  if (!raw) return null;
  const timestamp = Number(raw);
  return Number.isFinite(timestamp) && timestamp > 0 ? timestamp : null;
}

/** Current rule: dismissed forever. Future rules can compare `dismissedAt` to `now`. */
export function shouldShowInstallPrompt({
  mobile,
  installed,
  dismissedAt,
}: {
  mobile: boolean;
  installed: boolean;
  dismissedAt: number | null;
}): boolean {
  return mobile && !installed && dismissedAt === null;
}

export function getInstallInstructions(
  platform: InstallPromptPlatform,
  t: (key: string) => string,
): string[] {
  if (platform === 'ios') {
    return [t('install.ios.step1'), t('install.ios.step2'), t('install.ios.step3')];
  }
  return [t('install.android.step1'), t('install.android.step2'), t('install.android.step3')];
}

export function detectPlatform({ userAgent, maxTouchPoints = 0 }: DeviceLike): InstallPromptPlatform {
  return isIOSDevice({ userAgent, maxTouchPoints }) ? 'ios' : 'android';
}
