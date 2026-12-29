interface BadgingNavigator {
  setAppBadge?: (contents?: number) => Promise<void>;
  clearAppBadge?: () => Promise<void>;
}

export async function syncAppBadge(
  count: number,
  target?: BadgingNavigator,
): Promise<void> {
  const nav =
    target ??
    (typeof navigator !== 'undefined'
      ? (navigator as Navigator & BadgingNavigator)
      : undefined);
  if (!nav) return;
  try {
    if (count > 0) {
      await nav.setAppBadge?.(count);
    } else {
      await nav.clearAppBadge?.();
    }
  } catch {
    // Badging API is optional and can be denied; never break the app.
  }
}
