interface ViewportLike {
  height: number;
  offsetTop: number;
}

export interface AppViewportMetrics {
  height: number;
  offsetTop: number;
}

export function appViewportMetrics(
  viewport: Pick<ViewportLike, 'height' | 'offsetTop'> | null | undefined,
  fallbackHeight: number,
): AppViewportMetrics {
  const height =
    viewport && Number.isFinite(viewport.height) && viewport.height > 0
      ? viewport.height
      : fallbackHeight;
  const offsetTop =
    viewport && Number.isFinite(viewport.offsetTop) && viewport.offsetTop > 0
      ? viewport.offsetTop
      : 0;
  return {
    height: Math.max(1, Math.round(height)),
    offsetTop: Math.round(offsetTop),
  };
}

/**
 * Keep the app shell sized to the visible viewport. Mobile browsers shrink the
 * visual viewport (not the layout viewport) when the keyboard opens, which
 * otherwise leaves the fixed-height app taller than the usable screen and
 * forces the browser to pan the whole interface upward.
 */
export function syncAppViewport(doc: Document = document, win: Window = window): () => void {
  const root = doc.documentElement;
  const update = () => {
    const metrics = appViewportMetrics(win.visualViewport, win.innerHeight);
    root.style.setProperty('--app-height', `${metrics.height}px`);
    root.style.setProperty('--app-top', `${metrics.offsetTop}px`);
  };

  update();
  const viewport = win.visualViewport;
  viewport?.addEventListener('resize', update);
  viewport?.addEventListener('scroll', update);
  win.addEventListener('resize', update);
  win.addEventListener('orientationchange', update);

  return () => {
    viewport?.removeEventListener('resize', update);
    viewport?.removeEventListener('scroll', update);
    win.removeEventListener('resize', update);
    win.removeEventListener('orientationchange', update);
  };
}
