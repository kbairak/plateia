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

- [x] Visit <https://www.papaki.gr>

- [x] Search for **`getplateia.com`**

- [x] Add only the domain to cart — **skip all addons** (no Webhosting Starter, Personal email,
      Website Builder, or Iubenda)

- [x] Complete checkout (registrar contact info for Konstantinos Bairaktaris)

- [x] Keep Papaki login/2FA available; you will change nameservers next

## 2. Put DNS on Cloudflare

**Cost: €0** (Cloudflare Free plan: DNS + Universal SSL certificate).

- [x] Create/login at <https://dash.cloudflare.com>

- [x] Add site **`getplateia.com`** (free plan)

- [x] Cloudflare shows two nameservers (`piers.ns.cloudflare.com`, `sandy.ns.cloudflare.com`)

- [x] In Papaki domain control panel → Nameservers → set Cloudflare's two nameservers

- [x] Wait until Cloudflare says the domain is active (can take minutes to hours)

- [x] Do not create app/landing DNS records yet — Pages custom domains will add them

## 3. Production Supabase project

**Cost: $0/mo on Free plan** (fine for a few friends; pauses after 7 days idle, no backups,
500 MB DB limit). **Optional Pro: $25/mo** (daily backups, no pause, higher limits). Edge Functions
included in free tier (small invocation quota; negligible at beta volume).

- [x] Create project at <https://supabase.com/dashboard>
  - Name: `plateia`

  - Region: **Central EU (Frankfurt) — `eu-central-1`** (cannot be changed later)

  - Database password set

- [x] Note project ref (`neyifepkwurnflvlzkpo`), project URL (`https://neyifepkwurnflvlzkpo.supabase.co`),
      publishable/anon key (service role key stays secret in dashboard)

- [x] Link CLI locally:

  ```bash
  cd app
  npx supabase login
  npx supabase link --project-ref neyifepkwurnflvlzkpo
  ```

- [x] Push schema:

  ```bash
  npx supabase db push --remote
  ```

  Confirm migration `0001_init.sql` applied (single migration, includes badge fix).

- [ ] (Optional) create a Storage/DB backup policy — Supabase Pro gives daily backups; for a couple
      of friends the Free plan works but may pause after 7 days idle and has no backups

## 4. Hosted Supabase Auth config

**Cost: €0** (included in Supabase).

Dashboard → Authentication → URL Configuration:

- [x] Site URL: `https://app.getplateia.com`

- [x] Redirect URLs:
  - `https://app.getplateia.com`

  - `https://app.getplateia.com/auth/callback`

  - `https://app.getplateia.com/**`

Dashboard → Authentication → Providers → Email:

- [x] Email provider enabled

- [x] Confirm email confirmations set to off (matches local email-code sign-in)

- [x] Keep email-code sign-in as configured; no magic links

Dashboard → Authentication → Emails → Magic Link template:

- [x] Subject: `Your Plateia sign-in code`

- [x] Paste contents of `app/supabase/templates/magic_link.html`

- [x] Keep it code-only (no link) — copy says code expires in an hour; matches `otp_expiry: 3600`

Dashboard → Authentication → Rate Limits:

- [x] Raise **email sent per hour** to `100`

- [ ] Keep sign-in/OTP limits sensible (don't disable abuse protection)

---

## 5. Real email delivery (Resend)

**Cost: €0 on Resend free tier** (3,000 emails/mo, 100/day — plenty for beta; every sign-in sends
one). Paid Resend starts ~$20/mo if you outgrow it. Alternatives: Postmark ~$15/mo, SES
~$0.10/1,000 (small variable bill). DNS changes via Cloudflare €0. Resend may ask for a payment
method later only if upgrading.

- [x] Create account at <https://resend.com>

- [x] Add sending domain **`getplateia.com`**

- [x] Add the DNS records Resend shows into Cloudflare DNS — **DNS only (grey cloud)**:
  - [x] `CNAME send` → `send.forge.rmta.net` (SPF/return-path — Verified)

  - [x] `CNAME rsend` → `rsend-euw1.forge.rmta.net` (Verified)

  - [x] `TXT resend._domainkey` → DKIM key (Verified)

  - [x] DMARC already present: `TXT _dmarc` → `v=DMARC1; p=none;` (add `rua=` later optional)

- [x] Wait for Resend domain verification (green) — **Verified** (`send`, `rsend`, DKIM all green)

- [x] Create Resend API key (sending access)

- [x] In Supabase dashboard → Authentication → SMTP Settings:
  - Host: `smtp.resend.com`

  - Port: `587`

  - Username: `resend`

  - Password: Resend API key

  - Sender email: `noreply@getplateia.com`

  - Sender name: `Plateia`

- [x] Saved SMTP settings

- [ ] Send a test sign-in code from hosted Supabase Auth (or from the app after deploy)

- [ ] Verify DMARC/SPF/DKIM with <https://www.mail-tester.com> or MXToolbox

## 6. Mapbox + geocode Edge Function

**Cost: €0 for beta** (Mapbox free tier covers ~100k geocodes/mo; account may require a card on
file, but no charge within free tier — usage-based after). Supabase Edge Function invocations €0
within free quota.

- [x] Create/confirm Mapbox account + secret token with Geocoding permissions

- [x] Set Edge Function secret and deploy from `app/`:

  ```bash
  cd app
  npx supabase secrets set MAPBOX_SECRET_TOKEN=<mapbox-secret-token> --yes
  npx supabase functions deploy geocode --yes
  ```

- [x] Confirm `geocode` deployed to project `plateia` (`neyifepkwurnflvlzkpo`)

- [x] Function URL: `https://neyifepkwurnflvlzkpo.supabase.co/functions/v1/geocode` (401 without auth confirmed)

## 7. Deploy app static site (Cloudflare Pages)

**Cost: €0** (Cloudflare Pages free tier; custom domain + HTTPS included; GitHub repo free).

- [x] Cloudflare Dashboard → Workers & Pages → Pages → Direct Upload (no GitHub required)

- [x] Project name: `plateia-app`

- [x] Built production bundle with hosted env vars:
  - `VITE_SUPABASE_URL` = `https://neyifepkwurnflvlzkpo.supabase.co`

  - `VITE_SUPABASE_ANON_KEY` = hosted publishable key

  - Verified hosted URL present and no `127.0.0.1:54321` in `dist/assets`

- [x] Zipped `app/dist` and uploaded via Direct Upload → Deploy site → deployed to `plateia-app.pages.dev`

- [x] Verify `_redirects` and `_headers` are served in production (`/settings` deep link returns 200;
      `pages.dev/sw.js` has `no-cache`; custom-domain headers may settle as it initializes)

- [x] Custom domain → added **`app.getplateia.com`** (Cloudflare created CNAME)

- [x] Open <https://app.getplateia.com>; app loads with HTTPS and `/settings` returns 200

## 8. Deploy landing static site (Cloudflare Pages)

**Cost: €0** (Cloudflare Pages free tier; wrangler/direct upload free).

- [x] Created Cloudflare Pages project **`plateia-landing`** via Direct Upload

- [x] Zipped `landing_page/` and uploaded via Direct Upload → Deploy site → deployed to `plateia-landing.pages.dev`

- [x] Custom domain → added **`getplateia.com`** (replaced old Papaki parking A record with CNAME)

- [x] Verified CTA buttons on landing go to `https://app.getplateia.com`

- [x] Removed `.github/workflows/pages.yml` (GitHub Pages publishing disabled; apex DNS points
      at Cloudflare Pages)

## 9. DNS / TLS final checks

**Cost: €0** (Cloudflare DNS + SSL included).

- [x] `getplateia.com` loads landing with valid HTTPS

- [x] `app.getplateia.com` loads PWA with valid HTTPS

- [x] `_dmarc`, SPF, DKIM records resolve (Resend domain Verified)

- [x] Supabase Auth site URL + redirect URLs use `https://app.getplateia.com`

- [x] No `localhost` values remain in hosted auth/template settings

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

## 12. Web push notifications (hosted, one-time)

**Cost: €0** (Supabase Edge Functions + Vault within free tier; no Apple/Google account needed).

- [ ] Generate permanent production VAPID keys (`cd app && npm run vapid:generate`); back up the
      private key; never rotate casually (rotation invalidates every subscription)
- [ ] Add GitHub Actions secret `VITE_VAPID_PUBLIC_KEY` with the public key
- [ ] Set Edge Function secrets from `app/`: `npx supabase secrets set PUSH_DISPATCH_SECRET=<random>
      VAPID_PUBLIC_KEY=<public> VAPID_PRIVATE_KEY=<private>
      VAPID_SUBJECT=mailto:noreply@getplateia.com --yes`
- [ ] Create hosted Vault secrets in the Supabase SQL editor:
      `push_dispatch_url = https://neyifepkwurnflvlzkpo.supabase.co/functions/v1/push-dispatch` and
      `push_dispatch_secret = <same PUSH_DISPATCH_SECRET>`
- [ ] Deploy functions (`supabase functions deploy --remote=neyifepkwurnflvlzkpo --use-api --yes`,
      then `push-dispatch` with `--no-verify-jwt`; CI also does this)
- [ ] Confirm the function rejects missing/wrong `x-push-secret` with 401/403, and that the
      Postgres trigger enqueues via `pg_net` (check Supabase logs / send a real message)
- [ ] On a real installed phone: enable Message notifications in Settings, close the app, receive
      a message, verify single-thread tap opens the thread and multi-thread summary opens Chats

## 13. Beta ops notes

**Cost: €0/mo ongoing on free tiers**; only pay if you choose Supabase Pro ($25/mo) or exceed free
quotas (email >100/day, Mapbox >100k geocodes/mo).

- [ ] Keep secrets in Supabase/Cloudflare dashboards only — never commit them

- [ ] If a tester asks for account deletion before in-app deletion exists: delete their auth user
      from Supabase Dashboard (cascades owned rows)

- [ ] Watch email bounces/spam complaints in Resend dashboard

- [ ] Known deferrable items: expired-post purge job, shared rate-limit store, in-app account
      deletion, moderation console
