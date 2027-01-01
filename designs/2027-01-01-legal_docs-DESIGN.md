# Design: Beta Legal Pages, Contact Mailbox, and Self-Hosted Fonts

## Problem Statement

Plateia is entering a private beta with real users in the EU/Greece. It processes account emails,
approximate location and coordinates for proximity, user posts/messages, push subscriptions,
reports/blocks, and moderation data. Without minimum legal disclosures, a clear content policy, and
a working private contact channel, the beta is not ready to invite users.

A previous attempt spent too much time building polished, mobile-friendly legal pages under the
landing site and wiring them into login. This design keeps the deliverable minimal: two honest
documents, accessible before signup, plus a working `info@getplateia.com` mailbox visible in
Resend.

## Goals

- Publish a plain-language Privacy Policy and Terms of Use in English and Greek, accessible from
  the landing site and the login screen before signup.

- Cover the practical GDPR, consumer-protection, and community-safety baseline for a private beta.

- Use one public contact address, `info@getplateia.com`, and make incoming mail readable/repliable
  in Resend without building an app inbox.

- Avoid new backend features, tracking, consent infrastructure, or retention jobs.

- Remove the landing site's runtime Google Fonts request by self-hosting the existing typefaces.

- Record the minimum non-code operator checklist (processor agreements, deletion/access handling,
  breach response).

## Out of Scope

- Cookie consent banner or consent management platform.

- Analytics, advertising pixels, or new third-party scripts.

- Separate Cookie Policy, separate Community Guidelines page, or separate Imprint page.

- Checkbox-based acceptance, stored acceptance records, or acceptance versioning.

- Automated data export, DSAR tooling, or consent database.

- New data retention/purge jobs. The policy describes current behaviour honestly; concrete purge
  schedules are deferred until before public launch.

- Full DSA notice-and-action machinery, transparency reporting, or formal legal review.

- Keeping Google Fonts or any runtime third-party font/CDN request.

- Business registration, VAT/ΑΦΜ details, payments, donations, or consumer-sales terms.

- Legal pages inside the SPA or a new app route.

- Deleting or migrating Papaki domain services beyond mail-routing changes needed for Resend.

## Proposed Solution

Ship two static legal pages on the existing landing site:

- `/privacy` and `/terms` in English.

- `/privacy/el` and `/terms/el` in Greek.

The landing footer links to both documents in the current locale. The login screen adds one notice
with links:

> By signing in, you agree to Terms and confirm you are 18+. Privacy Policy.

No checkbox, no acceptance table, no bundled consent. Push notification permission remains a
separate browser prompt. Optional processing added later (analytics/marketing) will require its own
opt-in, not a Privacy Policy checkbox.

The Privacy Policy is the GDPR transparency notice for controller **Konstantinos Bairaktaris**, an
individual based in Greece, contact `info@getplateia.com`. It covers:

- Data categories: email, auth session data, approximate area/coordinates used for distance, posts,
  messages, shortlist/block/report data, push subscription data, moderation actions, IP and
  provider logs, geocoding queries, and emails sent to `info@getplateia.com`.

- Purposes and lawful bases: providing the service, safety/moderation/security, legal compliance,
  and push consent.

- Recipients/processors: Supabase (EU region), Cloudflare, Resend, Mapbox, and browser push
  delivery; international-transfer safeguards where applicable. No Google Fonts recipient because
  fonts become self-hosted.

- Retention described against current behaviour: account and content until deletion or moderation
  removal; safety/report data as long as needed for moderation/legal needs; provider logs/backups
  per provider terms. No invented purge periods.

- Rights and Greek supervisory authority (HDPA), account deletion through Settings, and the contact
  email for other requests.

- Storage/cookies: strictly necessary auth/localStorage/PWA state; no analytics or tracking
  cookies; no cookie banner.

- Age: 18+ only; not directed to children.

- Security, changes, and effective date.

Terms of Use includes the community rules in a clear section:

- Beta service provided as-is, may change or stop, no availability guarantee, possible data reset.

- Eligibility 18+, account responsibility, one account.

- Acceptable use/community rules: no harassment, hate, threats, sexual content involving minors,
  illegal services, scams, spam, doxxing, or impersonation; NSFW posts must be flagged.

- User content ownership and limited licence to host/display/moderate.

- Moderation: reporting, blocking, removal, suspension, ban, and contact route.

- Offline meetups: no background checks, no guarantees, meet safely at own risk.

- Liability/disclaimers that do not exclude non-waivable Greek/EU consumer rights.

- Account deletion/termination, IP, changes, Greek governing law, and contact details.

Both documents use plain language, an effective/last-updated date, and no external scripts or
third-party font requests. The Greek versions are complete translations, not summaries. There is no
English-prevails clause against Greek consumers.

### Self-hosted fonts

Replace the landing site's Google Fonts stylesheet/preconnects with local WOFF2 font assets served
from the landing build. Preserve the current visual typography and language coverage (including
Greek where currently supported), include font license files, and keep a system-font fallback
stack. Legal pages use the same self-hosted landing styles, so no Google Fonts request occurs
anywhere.

### Contact mailbox

Papaki check confirmed no active email product/mailbox under `getplateia.com`; the Email Manager
reported no existing accounts. Root MX still points to Papaki's old mail host and is unused.

Configure Resend receiving:

- Enable receiving on the verified domain and create a Resend Inbox for `info@getplateia.com`.

- Switch root MX from the Papaki mail host to the Resend receiving MX.

- Keep outbound auth email working: verify Resend DKIM/SPF/DMARC and Supabase OTP delivery after
  the MX change; do not remove records blindly.

- Use Resend's dashboard Inbox to read and reply; no webhook/backend inbox is built.

- Publish the legal pages/contact only after a real external test email to `info@getplateia.com`
  arrives in Resend and a sign-in code still arrives.

## Key Design Decisions

| Decision               | Choice                                                       | Rationale                                                                |
| ---------------------- | ------------------------------------------------------------ | ------------------------------------------------------------------------ |
| Document set           | Privacy Policy + Terms with community rules section          | Minimum user-facing baseline; avoids extra pages                         |
| Operator               | Konstantinos Bairaktaris, individual, Greece, no ΑΦΜ/address | Confirmed current operation; no monetization/entity                      |
| Operating location/law | Greece/EU, HDPA, Greek law                                   | Service and operator in Greece; EU users                                 |
| Acceptance             | Login notice only; no checkbox or acceptance DB              | Terms acceptance is contract, not GDPR consent; keeps scope small        |
| Languages              | Complete English + Greek static versions                     | Greek-facing service needs understandable disclosures                    |
| Hosting                | Static landing routes, not SPA                               | Accessible pre-signup; simple deploy and link                            |
| Cookie banner          | None                                                         | No analytics/non-essential cookies; only storage disclosure needed       |
| Third-party fonts      | Self-host existing landing WOFF2 fonts in beta               | Removes Google IP transfer; simplifies privacy copy; small static change |
| Retention              | No new purge jobs; policy states real criteria               | Avoids backend work; honest for beta                                     |
| Contact mailbox        | `info@getplateia.com` through Resend Inbox                   | User wants mail visible/repliable in Resend                              |
| Mail routing           | Switch root MX to Resend because no Papaki mailboxes exist   | Confirmed unused; test before publishing                                 |
| Moderation/DSA         | Rules + report/block + contact; no full DSA machinery        | Private-beta minimum; revisit before public launch                       |
| Internal compliance    | Non-code operator checklist                                  | DPAs/deletion/breach hygiene required but not user-facing                |

## Integration Points

- **Landing site**: existing static/Nunjucks build, locale catalogs, footer, styles, and Cloudflare
  Pages deploy. New legal routes must build for both English and Greek and stay mobile-readable.
  Replace Google Fonts `<link>`/preconnect tags with local `@font-face` assets and license files.

- **Font assets**: bundle only required WOFF2 files/weights and subsets, keep them in the landing
  public output, and verify Greek/English glyph coverage and visual parity before deploy.

- **App login screen**: localized notice with Terms/Privacy links and 18+ wording. No new route and
  no database write.

- **App localization catalogs**: new notice keys in English and Greek.

- **DNS/Cloudflare + Resend**: manual operational configuration for receiving/inbox and MX; verify
  against existing sending DNS and Supabase OTP sign-in.

- **Papaki**: domain remains at Papaki; its old mail routing is unused. No active Papaki mailboxes
  to preserve.

- **Production email runbook**: update with Resend receiving/inbox setup, MX change, rollback
  record, and test evidence.

- **Existing privacy invariants that must not break**: no coordinates in read RPC responses;
  posters anonymous until chat; no guest access; account deletion cascade continues to remove
  account data.

## Data & Schema

- No database migrations, tables, columns, RPCs, or RLS changes.

- No saved acceptance record, consent record, or analytics event.

- No new collection. `info@getplateia.com` receives user correspondence through Resend; messages
  are stored by Resend and can be deleted there. Self-hosted fonts cause no third-party request.

- Existing retention behaviour is disclosed as-is: posts/messages/profiles remain until account
  deletion or moderation removal; reports/safety data remain as needed for moderation/legal needs;
  push subscriptions follow existing pruning; infrastructure logs/backups follow provider terms.

- Account deletion currently cascades through auth-user deletion; the policy points to Settings for
  erasure and to `info@getplateia.com` for other rights requests.

## Non-Functional Requirements

- **Performance**: static pages only; fonts served from the same origin with only needed weights
  and fallbacks. No third-party font round-trip.

- **Security**: no secrets or personal data in repo; legal pages static; contact email public by
  design. Do not commit DNS/Resend credentials.

- **Accessibility**: readable typography, semantic headings/links, mobile-friendly layout matching
  landing; legal links open without auth.

- **Observability**: no app telemetry. Verify via link checks, production build, and real Resend
  inbound/outbound tests.

- **Backwards compatibility**: existing landing routes/locales and auth email delivery must keep
  working. Changing MX must not break OTP sign-in.

## Error Handling

- **Broken legal links or missing locale page**: fail before deploy via landing build/tests and
  manual link check; both locale routes must return 200.

- **Unfinished Greek copy**: do not publish partial translations; ship both languages complete.

- **Resend MX misconfiguration**: snapshot current DNS first; if mail routing breaks, restore the
  previous MX record and debug before publishing. Since no existing mailboxes use Papaki, loss of
  unreachable inbound mail is the only new-address risk; outbound OTP delivery is the critical
  regression to test.

- **Resend inbox not receiving**: do not publish `info@getplateia.com` as live contact until an
  external test message appears in Resend and a reply works.

- **Missing/broken font asset**: system-font fallback stack keeps text readable; verify no 404s and
  visual parity in both locales before deploy.

- **Policy becomes inaccurate after product change**: treat legal copy as part of the change
  checklist for any new data category, processor, or tracker.

## Phasing

- **MVP (private beta)**: bilingual Privacy + Terms on landing, footer links, login notice with 18+
  wording, self-hosted landing fonts, working Resend Inbox for `info@getplateia.com`, internal
  operator checklist, deployment verification.

- **Deferred (before public launch / monetization)**: formal legal review, concrete retention/purge
  schedules, acceptance record if needed, DSA review, business/entity details and consumer-sales
  terms if monetized.

## Success Criteria

- [ ] `/privacy`, `/terms`, `/privacy/el`, `/terms/el` return 200 and are linked from the landing
      footer in the matching locale.

- [ ] Login shows the localized notice: agree to Terms, confirm 18+, Privacy Policy link; no
      checkbox and no new DB write.

- [ ] Privacy Policy names Konstantinos Bairaktaris, Greece, `info@getplateia.com`, and covers
      data, purposes/legal bases, processors/transfers, retention, rights/HDPA, storage/cookies,
      age, and changes.

- [ ] Terms includes beta terms, 18+, community rules, moderation/report/block, content licence,
      meetup safety, liability limits preserving mandatory consumer rights, deletion, Greek law.

- [ ] Papaki shows no active mailbox; root MX points to Resend receiving; Resend Inbox exists for
      `info@getplateia.com`.

- [ ] External test email to `info@getplateia.com` appears in Resend and can be replied to.

- [ ] Supabase email-code sign-in still delivers after DNS change.

- [ ] No cookie banner, no new analytics/trackers; no runtime Google Fonts or third-party font
      request. Self-hosted fonts render correctly in English and Greek with licenses included.

- [ ] Internal checklist records processor DPAs/terms (Supabase, Cloudflare, Resend, Mapbox),
      deletion/access handling, and breach response.

- [ ] `make check` and `make build` pass; production landing deploy verified.

## Open Questions

None.
