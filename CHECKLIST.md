# Online private beta checklist

Goal: `getplateia.com` (landing) → `app.getplateia.com` (PWA) → Supabase (EU) + email sign-in +
geocode Edge Function. No Node host.

Work top to bottom; tick boxes as you go. Commands assume repo root unless noted.

**Expected cost for the whole beta: ~€12/yr domain + €0/mo** on free tiers (Supabase Free + Resend
Free + Mapbox Free + Cloudflare Pages/DNS + Edge Functions). Optional Supabase Pro is **$25/mo**
(backups, no 7-day pause). No Node host cost. Prices are indicative; check each checkout (VAT may
apply).

---

## 0. Before you start

**Cost: €0.** Local tools (Node, Docker, Supabase CLI) are free.

- [ ] Make sure local app still passes: `make check && make db-test`

- [ ] Have your Mapbox secret token handy (from local `app/supabase/functions/.env`)

- [ ] Decide an email provider — **Resend** is the easiest for this checklist (Postmark/SES also
      work; swap DNS/SMTP values accordingly)

---

## 1. Buy the domain

**Cost: ~€10–20/yr + VAT at Papaki** (check the cart; .com renewal price may differ from first-year
promo). Addons are optional if you select them — skip them → €0 extra.

- [ ] Visit <https://www.papaki.gr>

- [ ] Search for **`getplateia.com`**

- [ ] Add only the domain to cart — **skip all addons** (no Webhosting Starter, Personal email,
      Website Builder, or Iubenda)

- [ ] Complete checkout (registrar contact info for Konstantinos Bairaktaris)

- [ ] Keep Papaki login/2FA available; you will change nameservers next

## 2. Put DNS on Cloudflare

**Cost: €0** (Cloudflare Free plan: DNS + Universal SSL certificate).

- [ ] Create/login at <https://dash.cloudflare.com>

- [ ] Add site **`getplateia.com`** (free plan)

- [ ] Cloudflare shows two nameservers (e.g. `xxx.ns.cloudflare.com`)

- [ ] In Papaki domain control panel → Nameservers → set Cloudflare's two nameservers

- [ ] Wait until Cloudflare says the domain is active (can take minutes to hours)

- [ ] Do not create app/landing DNS records yet — Pages custom domains will add them

## 3. Production Supabase project

**Cost:
$0/mo on Free plan** (fine for a few friends; pauses after 7 days idle, no backups,
500 MB DB limit). **Optional Pro: $25/mo**
(daily backups, no pause, higher limits). Edge Functions included in free tier (small invocation
quota; negligible at beta volume).

- [ ] Create project at <https://supabase.com/dashboard>
  - Name: `plateia`

  - Region: **Central EU (Frankfurt) — `eu-central-1`** (cannot be changed later)

  - Save the database password in your password manager

- [ ] Note project ref, project URL (`https://<ref>.supabase.co`), anon key, service role key

- [ ] Link CLI locally:

  ```bash
  cd app
  npx supabase login
  npx supabase link --project-ref <project-ref>
  ```

- [ ] Push schema:

  ```bash
  npx supabase db push
  ```

  Confirm migration `0001_init.sql` applied (single migration, includes badge fix).

- [ ] (Optional) create a Storage/DB backup policy — Supabase Pro gives daily backups; for a couple
      of friends the Free plan works but may pause after 7 days idle and has no backups

## 4. Hosted Supabase Auth config

**Cost: €0** (included in Supabase).

Dashboard → Authentication → URL Configuration:

- [ ] Site URL: `https://app.getplateia.com`

- [ ] Redirect URLs:
  - `https://app.getplateia.com`

  - `https://app.getplateia.com/auth/callback`

  - `https://app.getplateia.com/**`

Dashboard → Authentication → Providers → Email:

- [ ] Email provider enabled

- [ ] Confirm email confirmations setting matches local (off for email-code sign-in)

- [ ] Keep email-code sign-in as configured; no magic links

Dashboard → Authentication → Emails → Magic Link template:

- [ ] Subject: `Your Plateia sign-in code`

- [ ] Paste contents of `app/supabase/templates/magic_link.html`

- [ ] Keep it code-only (no link) — copy says code expires in an hour; matches `otp_expiry: 3600`

Dashboard → Authentication → Rate Limits:

- [ ] Raise **email sent per hour** from the default to something usable for beta (e.g. 100)

- [ ] Keep sign-in/OTP limits sensible (don't disable abuse protection)

---

## 5. Real email delivery (Resend)

**Cost: €0 on Resend free tier** (3,000 emails/mo, 100/day — plenty for beta; every sign-in sends
one). Paid Resend starts ~$20/mo if you outgrow it. Alternatives: Postmark ~$15/mo, SES
~$0.10/1,000 (small variable bill). DNS changes via Cloudflare €0. Resend may ask for a payment
method later only if upgrading.

- [ ] Create account at <https://resend.com>

- [ ] Add sending domain **`getplateia.com`** (or `mail.getplateia.com`; domain-level is simpler)

- [ ] Add the DNS records Resend shows into Cloudflare DNS — **DNS only (grey cloud)**:
  - [ ] SPF (`TXT` on `@` / sending domain; only one SPF record)

  - [ ] DKIM (`TXT`/`CNAME` records Resend shows)

  - [ ] Return-path / MAIL FROM record if Resend asks

  - [ ] DMARC: `TXT` `_dmarc` → `v=DMARC1; p=none; rua=mailto:dmarc@getplateia.com`

- [ ] Wait for Resend domain verification (green)

- [ ] Create Resend API key (sending permission)

- [ ] In Supabase dashboard → Authentication → SMTP Settings:
  - Host: `smtp.resend.com`

  - Port: `587`

  - Username: `resend`

  - Password: `<Resend API key>`

  - Sender email: `noreply@getplateia.com` (or `login@getplateia.com`)

  - Sender name: `Plateia`

- [ ] Save; send a test sign-in code from hosted Supabase Auth (or from the app after deploy)

- [ ] Verify DMARC/SPF/DKIM with <https://www.mail-tester.com> or MXToolbox

## 6. Mapbox + geocode Edge Function

**Cost: €0 for beta** (Mapbox free tier covers ~100k geocodes/mo; account may require a card on
file, but no charge within free tier — usage-based after). Supabase Edge Function invocations €0
within free quota.

- [ ] Create/confirm Mapbox account + secret token with Geocoding permissions

- [ ] Set Edge Function secret and deploy from `app/`:

  ```bash
  cd app
  npx supabase secrets set MAPBOX_SECRET_TOKEN=<mapbox-secret-token>
  npx supabase functions deploy geocode
  ```

- [ ] Confirm `geocode` exists in Supabase Dashboard → Edge Functions

- [ ] Note function URL: `https://<project-ref>.supabase.co/functions/v1/geocode`

## 7. Deploy app static site (Cloudflare Pages)

**Cost: €0** (Cloudflare Pages free tier; custom domain + HTTPS included; GitHub repo free).

- [ ] Cloudflare Dashboard → Workers & Pages → Create → Pages → Connect to Git

- [ ] Select repo `kbairak/plateia` (authorize GitHub if asked)

- [ ] Project name: `plateia-app`

- [ ] Configuration:
  - Root directory: `app`

  - Build command: `npm run build`

  - Build output directory: `dist`

- [ ] Environment variables (Production):
  - `VITE_SUPABASE_URL` = `https://<project-ref>.supabase.co`

  - `VITE_SUPABASE_ANON_KEY` = hosted anon key

- [ ] Deploy; verify `_redirects` and `_headers` are served in production

- [ ] Custom domain → add **`app.getplateia.com`** (Cloudflare auto-creates the DNS record if zone
      is in same account; otherwise add CNAME to the project's `*.pages.dev` hostname)

- [ ] Open <https://app.getplateia.com>; verify app loads, sign-in screen shows, no 404 on deep
      links (e.g. `/settings`)

## 8. Deploy landing static site (Cloudflare Pages)

**Cost: €0** (Cloudflare Pages free tier; wrangler/direct upload free).

Choose one:

**A. Direct upload (no Git build)**

- [ ] From repo root:

  ```bash
  npx wrangler pages deploy landing_page --project-name plateia-landing
  ```

- [ ] Custom domain → add **`getplateia.com`** (and `www.getplateia.com` if desired)

**B. Git integration**

- [ ] Cloudflare Pages → connect repo → root directory `landing_page`, no build command, output
      `landing_page` (or direct upload if dashboard complains)

- [ ] Custom domain → add **`getplateia.com`**

Also:

- [ ] Verify CTA buttons on landing go to `https://app.getplateia.com`

- [ ] If using Cloudflare for landing, disable/remove `.github/workflows/pages.yml` (otherwise
      GitHub Pages also publishes `landing_page/`; pick one host)

## 9. DNS / TLS final checks

**Cost: €0** (Cloudflare DNS + SSL included).

- [ ] `getplateia.com` loads landing with valid HTTPS

- [ ] `app.getplateia.com` loads PWA with valid HTTPS

- [ ] `_dmarc`, SPF, DKIM records resolve (Cloudflare DNS-only)

- [ ] Supabase Auth site URL + redirect URLs use `https://app.getplateia.com`

- [ ] No `localhost` values remain in hosted auth/template settings

## 10. Smoke test on a real phone

**Cost: €0** (data/SMS not needed; sign-in is email).

- [ ] Open `https://app.getplateia.com` on phone

- [ ] Enter real email → receive 6-digit code (check inbox + spam) → verify sign-in works

- [ ] Complete onboarding (display name, area, languages)

- [ ] Try address search → geocode suggestions appear (Mapbox token working)

- [ ] Create a post; verify it appears in My posts

- [ ] Second account/friend: mark Interested, start chat, send first message

- [ ] Verify author receives chat + unread badge

- [ ] Verify Interested badge clears after starting chat (still shows “Go to chat” in shortlist)

- [ ] Add to Home Screen / install PWA; reopen from icon

- [ ] Check expired post behavior and sign-out/sign-in on a fresh device

- [ ] Check Supabase logs for edge function errors (no Mapbox query/token logged)

## 11. Invite friends

**Cost: €0** (just share the link).

- [ ] Share `https://app.getplateia.com` with your testers

- [ ] (Optional) if the URL spreads beyond friends, add an invite allowlist before sharing widely

- [ ] Keep a note of any bugs/feedback; don't change schema without a migration

## 12. Beta ops notes

**Cost: €0/mo ongoing on free tiers**; only pay if you choose Supabase Pro ($25/mo) or exceed free
quotas (email >100/day, Mapbox >100k geocodes/mo).

- [ ] Keep secrets in Supabase/Cloudflare dashboards only — never commit them

- [ ] If a tester asks for account deletion before in-app deletion exists: delete their auth user
      from Supabase Dashboard (cascades owned rows)

- [ ] Watch email bounces/spam complaints in Resend dashboard

- [ ] Known deferrable items: expired-post purge job, shared rate-limit store, in-app account
      deletion, moderation console, web push
