import { createClient } from '@supabase/supabase-js';
import { expect, type Page } from '@playwright/test';

const URL = process.env.VITE_SUPABASE_URL ?? '';
const ANON = process.env.VITE_SUPABASE_ANON_KEY ?? '';
const SERVICE = process.env.SUPABASE_SERVICE_ROLE_KEY ?? '';
const PASSWORD = 'password123';

/** Fail loudly rather than ever touching a non-local project. */
export function assertLocalSupabase(): void {
  if (!/127\.0\.0\.1|localhost/.test(URL)) {
    throw new Error(`E2E must run against local Supabase, got URL="${URL}"`);
  }
  if (!SERVICE) throw new Error('SUPABASE_SERVICE_ROLE_KEY is required for local E2E helpers');
  if (!ANON) throw new Error('VITE_SUPABASE_ANON_KEY is required for local E2E helpers');
}

function emailFor(tag: string): string {
  return `${tag}-${Date.now()}-${Math.floor(Math.random() * 1000)}@example.com`;
}

export function createAdminClient() {
  assertLocalSupabase();
  return createClient(URL, SERVICE, { auth: { persistSession: false } });
}

export async function createConfirmedUserAccount(
  tag: string,
): Promise<{ email: string; id: string }> {
  const admin = createAdminClient();
  const email = emailFor(tag);
  const { data, error } = await admin.auth.admin.createUser({
    email,
    email_confirm: true,
    password: PASSWORD,
  });
  if (error || !data.user) throw error ?? new Error('could not create user');
  return { email, id: data.user.id };
}

export async function createConfirmedUser(tag: string): Promise<string> {
  return (await createConfirmedUserAccount(tag)).email;
}

async function fetchTokens(email: string): Promise<{ access_token: string; refresh_token: string }> {
  const res = await fetch(`${URL}/auth/v1/token?grant_type=password`, {
    method: 'POST',
    headers: { 'content-type': 'application/json', apikey: ANON },
    body: JSON.stringify({ email, password: PASSWORD }),
  });
  if (!res.ok) throw new Error(`sign-in failed: ${res.status}`);
  return (await res.json()) as { access_token: string; refresh_token: string };
}

/** Sign a browser page in directly, then land on the app root. */
export async function signIn(page: Page, email: string): Promise<void> {
  const tokens = await fetchTokens(email);
  await page.goto('/login');
  await page.waitForFunction(() => Boolean((window as unknown as { __supabase?: unknown }).__supabase));
  await page.evaluate(async (t) => {
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    await (window as any).__supabase.auth.setSession({
      access_token: t.access_token,
      refresh_token: t.refresh_token,
    });
  }, tokens);
  // Mark the first-run swipe coach as seen so it never covers deck interactions.
  await page.evaluate(() => {
    window.localStorage.setItem('plateia.swipeHelpSeen', '1');
    window.localStorage.setItem('plateia.installPrompt.dismissedAt', String(Date.now()));
  });
  await page.goto('/deck');
}

/** Deterministic geocode success so E2E does not depend on Mapbox/Edge Functions. */
export async function mockGeocodeSuccess(page: Page): Promise<void> {
  const headers = {
    'access-control-allow-origin': '*',
    'access-control-allow-headers': 'authorization, x-client-info, apikey, content-type',
    'access-control-allow-methods': 'POST, OPTIONS',
  };
  await page.route('**/functions/v1/geocode', async (route) => {
    const request = route.request();
    if (request.method() === 'OPTIONS') {
      await route.fulfill({ status: 204, headers });
      return;
    }
    let query = '';
    try {
      query = ((request.postDataJSON() as { query?: string } | null)?.query ?? '').trim();
    } catch {
      query = '';
    }
    const area = query || 'Exarchia';
    await route.fulfill({
      status: 200,
      headers: { ...headers, 'content-type': 'application/json' },
      body: JSON.stringify({
        results: [
          {
            id: 'mock-place',
            label: `${area}, Test Region`,
            areaLabel: area,
            longitude: 23.7275,
            latitude: 37.9838,
          },
        ],
      }),
    });
  });
}

interface LocationLabels {
  resolve: string;
  suggestions: string;
  warning: string;
}

/** Click Resolve location and pick the first suggestion (or accept the failure warning). */
export async function resolveLocation(
  page: Page,
  labels: LocationLabels = {
    resolve: 'Resolve location',
    suggestions: 'Location suggestions',
    warning: "We couldn't pin your area.",
  },
): Promise<void> {
  await page.getByRole('button', { name: labels.resolve }).click();
  const suggestions = page.getByRole('list', { name: labels.suggestions });
  const warning = page.getByText(labels.warning);
  await expect(suggestions.or(warning)).toBeVisible({ timeout: 15_000 });
  if (await suggestions.isVisible()) {
    await suggestions.getByRole('button').first().click();
  }
}

/** Complete the onboarding form (handle + area + languages already defaulted). */
export async function completeOnboarding(page: Page, handle: string, area: string): Promise<void> {
  await page.waitForURL('**/onboarding', { timeout: 15_000 });
  await mockGeocodeSuccess(page);
  await page.getByLabel('Display name').fill(handle);
  await page.getByPlaceholder(/Exarchia/).fill(area);
  await resolveLocation(page);
  await page.getByRole('button', { name: 'Enter the square' }).click();
  await page.waitForURL('**/deck', { timeout: 15_000 });
}
