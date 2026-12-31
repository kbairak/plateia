import { describe, expect, it } from 'vitest';
import { appViewportMetrics } from './viewport';

describe('app viewport metrics', () => {
  it('uses visual viewport height when the keyboard shrinks it', () => {
    expect(appViewportMetrics({ height: 412.6, offsetTop: 0 }, 800)).toEqual({
      height: 413,
      offsetTop: 0,
    });
  });

  it('falls back to innerHeight when visualViewport is missing or invalid', () => {
    expect(appViewportMetrics(null, 800.4)).toEqual({ height: 800, offsetTop: 0 });
    expect(appViewportMetrics({ height: 0, offsetTop: 0 }, 800)).toEqual({
      height: 800,
      offsetTop: 0,
    });
  });

  it('tracks positive visual viewport offset and clamps negatives', () => {
    expect(appViewportMetrics({ height: 400, offsetTop: 120.7 }, 800)).toEqual({
      height: 400,
      offsetTop: 121,
    });
    expect(appViewportMetrics({ height: 400, offsetTop: -10 }, 800)).toEqual({
      height: 400,
      offsetTop: 0,
    });
  });
});
