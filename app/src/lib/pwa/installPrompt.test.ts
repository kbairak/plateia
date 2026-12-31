import { describe, expect, it } from 'vitest';
import {
  detectPlatform,
  getInstallInstructions,
  isMobileDevice,
  isStandaloneMode,
  readDismissedAt,
  shouldShowInstallPrompt,
} from './installPrompt';

const displayMode = {
  standalone: false,
  minimalUi: false,
  fullscreen: false,
  windowControlsOverlay: false,
};

describe('install prompt detection', () => {
  it('recognizes mobile UAs and iPadOS touch devices', () => {
    expect(isMobileDevice({ userAgent: 'Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X)' })).toBe(true);
    expect(isMobileDevice({ userAgent: 'Mozilla/5.0 (Linux; Android 16; Pixel 9)' })).toBe(true);
    expect(isMobileDevice({ userAgent: 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)', maxTouchPoints: 5 })).toBe(true);
    expect(isMobileDevice({ userAgent: 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)', maxTouchPoints: 0 })).toBe(false);
    expect(isMobileDevice({ userAgent: 'Mozilla/5.0 (X11; Linux x86_64)' })).toBe(false);
    expect(isMobileDevice({ userAgent: 'desktop', userAgentData: { mobile: true } })).toBe(true);
  });

  it('detects standalone modes on Android and iOS', () => {
    expect(isStandaloneMode(displayMode, false)).toBe(false);
    expect(isStandaloneMode(displayMode, true)).toBe(true);
    expect(isStandaloneMode({ ...displayMode, standalone: true }, false)).toBe(true);
    expect(isStandaloneMode({ ...displayMode, minimalUi: true }, false)).toBe(true);
    expect(isStandaloneMode({ ...displayMode, fullscreen: true }, false)).toBe(true);
  });

  it('reads dismissal timestamps', () => {
    expect(readDismissedAt({ getItem: () => null })).toBeNull();
    expect(readDismissedAt({ getItem: () => 'not-a-number' })).toBeNull();
    expect(readDismissedAt({ getItem: () => '1700000000000' })).toBe(1700000000000);
  });

  it('only shows on mobile browsers that are not installed and not dismissed', () => {
    expect(shouldShowInstallPrompt({ mobile: true, installed: false, dismissedAt: null })).toBe(true);
    expect(shouldShowInstallPrompt({ mobile: false, installed: false, dismissedAt: null })).toBe(false);
    expect(shouldShowInstallPrompt({ mobile: true, installed: true, dismissedAt: null })).toBe(false);
    expect(shouldShowInstallPrompt({ mobile: true, installed: false, dismissedAt: 1700000000000 })).toBe(false);
  });

  it('returns platform-specific menu instructions', () => {
    const t = (key: string) =>
      ({
        'install.ios.step1': 'Tap the Share button.',
        'install.ios.step2': 'Choose Add to Home Screen.',
        'install.ios.step3': 'Tap Add.',
        'install.android.step1': 'Open your browser menu.',
        'install.android.step2': 'Choose Install app or Add to Home screen.',
        'install.android.step3': 'Confirm the install.',
      })[key] ?? key;
    expect(detectPlatform({ userAgent: 'iPhone' })).toBe('ios');
    expect(detectPlatform({ userAgent: 'Android' })).toBe('android');
    expect(getInstallInstructions('ios', t).join(' ')).toContain('Add to Home Screen');
    expect(getInstallInstructions('android', t).join(' ')).toContain('browser menu');
  });
});
