import dotenv from 'dotenv';

// Load server-side env from .env.local (then .env as a fallback).
dotenv.config({ path: '.env.local' });
dotenv.config();

export const env = {
  SUPABASE_URL: process.env.SUPABASE_URL ?? process.env.VITE_SUPABASE_URL ?? '',
  SUPABASE_ANON_KEY: process.env.SUPABASE_ANON_KEY ?? process.env.VITE_SUPABASE_ANON_KEY ?? '',
  MAPBOX_SECRET_TOKEN: process.env.MAPBOX_SECRET_TOKEN ?? '',
  PORT: Number(process.env.PORT ?? 8787),
};

export function assertServerEnv(): string[] {
  const missing: string[] = [];
  if (!env.SUPABASE_URL) missing.push('SUPABASE_URL');
  if (!env.SUPABASE_ANON_KEY) missing.push('SUPABASE_ANON_KEY');
  return missing;
}
