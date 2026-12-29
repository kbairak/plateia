import { createClient } from '@supabase/supabase-js';
import type { Page } from '@playwright/test';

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

export async function createConfirmedUser(tag: string): Promise<string> {
  const admin = createAdminClient();
  const email = emailFor(tag);
  const { data, error } = await admin.auth.admin.createUser({
    email,
    email_confirm: true,
    password: PASSWORD,
  });
  if (error || !data.user) throw error ?? new Error('could not create user');
  return email;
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

/** Complete the onboarding form (handle + area + languages already defaulted). */
export async function completeOnboarding(page: Page, handle: string, area: string): Promise<void> {
  await page.waitForURL('**/onboarding', { timeout: 15_000 });
  await page.getByLabel('Display name').fill(handle);
  await page.getByPlaceholder(/Exarchia/).fill(area);
  await page.getByRole('button', { name: 'Enter the square' }).click();
  await page.waitForURL('**/deck', { timeout: 15_000 });
}
