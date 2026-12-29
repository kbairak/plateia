// Keeps the hosted Supabase Auth magic-link/OTP email template in sync with
// supabase/templates/magic_link.html via the Management API.
//
// Run from app/ with SUPABASE_ACCESS_TOKEN and SUPABASE_PROJECT_REF set:
//   node scripts/sync-auth-template.mjs
//
// Only touches the OTP/magic-link template + OTP length/expiry; SMTP, site URL,
// redirects and other dashboard settings are left untouched.

import { readFileSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');

function readSubject() {
  const config = readFileSync(path.join(ROOT, 'supabase/config.jsonc'), 'utf8');
  const match = config.match(/"magic_link"\s*:\s*\{[\s\S]*?"subject"\s*:\s*"([^"]+)"/);
  if (!match) throw new Error('Could not find magic_link subject in supabase/config.jsonc');
  return match[1];
}

const token = process.env.SUPABASE_ACCESS_TOKEN;
const projectRef = process.env.SUPABASE_PROJECT_REF;
if (!token || !projectRef) {
  console.error('SUPABASE_ACCESS_TOKEN and SUPABASE_PROJECT_REF are required');
  process.exit(1);
}

const subject = readSubject();
const content = readFileSync(path.join(ROOT, 'supabase/templates/magic_link.html'), 'utf8');

const response = await fetch(`https://api.supabase.com/v1/projects/${projectRef}/config/auth`, {
  method: 'PATCH',
  headers: {
    Authorization: `Bearer ${token}`,
    'Content-Type': 'application/json',
  },
  body: JSON.stringify({
    mailer_subjects_magic_link: subject,
    mailer_templates_magic_link_content: content,
    mailer_otp_length: 6,
    mailer_otp_exp: 3600,
  }),
});

if (!response.ok) {
  const body = await response.text().catch(() => '');
  console.error(`Failed to sync auth template (${response.status}): ${body.slice(0, 500)}`);
  process.exit(1);
}

console.log(`Synced Supabase magic-link/OTP template: "${subject}"`);
