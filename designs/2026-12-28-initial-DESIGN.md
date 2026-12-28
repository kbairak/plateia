# Design: Plateia

> **Plateia** — _the neighborhood square._
>
> A Tinder-style mobile PWA for a local "help board": people post short help requests/offers —
> local or not place-bound at all — browse a swipe deck filtered by distance or reach, shortlist
> the ones they like, and start an in-app chat when ready. Inspired by the Greek short story about
> physical πίνακες βοήθειας ("help boards") — favor-first, low-friction, humane.

## Problem Statement

The story imagines neighborhoods where a public board lets anyone post a scrap of paper asking for
or offering help — a tray of pastitsio, a bike repair, a walking companion, a reading session,
plumbing help. It works because it is low-friction, local, and human. Existing tools (classifieds,
social networks, marketplaces) are either too transactional, too global, or too high-friction to
reproduce that feel.

This project builds a real-world, browser-first mobile app that captures the board's character and
adds the affordances a physical board lacks: distance filtering, private chat, and safety controls.
It is a personal project meant to be exercised in a browser before any app-store release.

**Who is affected:** anyone wanting to give or receive local, non-commercial help — neighbors,
hobbyists, and people with a specific need or offer.

## Goals

- A user can sign up (emailed one-time code), set their own location and languages, and
  immediately browse a swipe deck of posts — filtered to a **distance they control** (`Near me`)
  **or** to **location-free `Remote`** posts that reach everyone (`Remote` / `All`), further
  filterable by **language** so `Remote` reach is actually readable.

- Swiping left (skip) and right (interested) both persist; right adds the post to an **Interested**
  shortlist the user can review and prune, and only tapping **"Start chat"** on a shortlisted post
  opens a live in-app chat thread between the two parties.

- Posts are free text (≤~500 chars) with a mandatory TTL and an author-set NSFW flag; location is
  prefilled from the user's profile and can be overridden in the composer. Posts disappear from
  decks when they expire or the author closes them.

- The app is installable as a PWA (manifest + service worker) and renders an offline shell on
  reload.

- The design is deliberately minimal: offer/request direction, categories, and money are **not**
  modeled — humans negotiate those in chat.

## Out of Scope

Aggressively excluded from the MVP (these are the roadmap, not the product):

- **Payments / money handoffs** — no money is modeled.

- **Third-party ID verification** — deferred; phone OTP is the future badge.

- **Reviews & ratings** — deferred.

- **Native app-store builds / Capacitor wrappers** — PWA only.

- **Media anywhere (posts and chat)** — text only for now. Images in chat are deferred, despite
  Supabase Storage making them cheap; posts stay text-only as public deck cards.

- **Admin moderation console** — report/block exist, human review UI does not.

- **NSFW auto-detection / classification** — self-tag only; under-tagging is handled reactively
  through reports.

- **Offer/request kind field** and any **category/tag taxonomy**.

- **Post titles** — posts are a single free-text field.

- **Guest / anonymous browsing** — an account is required to see or post anything.

- **Scoping Remote posts by timezone or region** — MVP scopes Remote reach by **language** only;
  geography/timezone scoping is not modeled.

## Proposed Solution

**Onboarding.** The first screen (intro/login) shows the name **Plateia** and its tagline — _"the
neighborhood square."_ An **account is required — there is no guest or anonymous browsing**. Sign up
with an emailed one-time code (Supabase Auth). The user sets a display handle
(pseudonymous), their own location via a Mapbox address field, and their **language set** via a
**searchable multi-select spanning the full ISO 639-1 list** (seeded from the browser locale). A
pill/chip row is not viable at ~184 languages. Location is required — it drives the `Near me` deck.
Languages are required too — they seed the language filter.

**Posting.** A post is **free `text`** (cap ~500 chars) + a required TTL chosen from presets
(`1h · 1d · 3d · 7d · 14d · 30d`, default `7d`, hard max `30d`) + a self-declared **`nsfw`** flag +
a **`lang`** (ISO 639-1). `lang` **defaults to the author's profile language** and is overridable
in the composer (with an optional "detect from text" suggestion). There is **no title** — one text
box keeps it paper-note-natural. A post is either **Local** or **Remote**:

- **Local** (default): location is **prefilled from the user's profile** and may be overridden in
  the composer via the same Mapbox address field; the backend geocodes the chosen address and
  stores coordinates. The post is distance-filtered like today.

- **Remote**: a **"Remote / anywhere"** toggle in the composer disables the location field entirely
  — for help that has no place (review my SoundCloud track, proofread my text, hop on a call). No
  coordinates, no area.

The post has a status (`open` / `closed` / `expired`). Authors can close a post manually; otherwise
it expires at its TTL. Whether a post is a request, an offer, or both is left entirely to the
humans.

**Browsing posts.** Posts can be browsed two ways over the same filtered set: **Cards** (the
Tinder-style swipe deck) and **List** (a scrollable list with inline Interested/Skip). A
`Cards | List` toggle sits in the filter bar.

**Swipe deck.** Two filters select which posts appear: a **reach mode** — **`Near me`** (default),
**`Remote`**, or **`All`** (`Near me` ∪ `Remote`) — and a **language filter**. `Near me` shows
`open`, non-expired **Local** posts within a distance slider (default **25 km**, range **1-100 km**)
of the user's own location. `Remote` shows **Remote** posts globally, ranked by recency. The
**language filter** is a **searchable multi-select** (not pill buttons) that **defaults to the
viewer's profile languages**, with an explicit **"Any language"** choice to clear it — there is no
implicit "auto" mode. Always excluded: the user's own posts, posts they have already swiped, posts
by blocked users, and — unless the viewer opts in — **NSFW posts**. Sort modes: **Recent** (default)
and **Nearest** (`Nearest` is meaningless for Remote posts). Left = skip (never resurfaces); right =
add to the Interested shortlist. A **"Show NSFW"** toggle in settings/filters opts a viewer into
seeing `nsfw`-tagged posts (hidden by default).

**Interest → shortlist → chat.** A right swipe does **not** start a conversation. It adds the post
to an **"Interested"** shortlist and increments an anonymous interest count on the post. The user
keeps swiping and accumulates shortlisted posts freely. A separate **"Interested" tab** — whose
bottom-nav item carries a **count badge** of the current shortlist size — lists them
(Recent first); there the user can discard any (swipe left / ✕) or open one and tap **"Start
chat"**, which opens a private thread — but a **thread stays invisible to the other party until the
first message is sent**, so the author's first real signal is an actual message rather than a tap.
The conversation is text-only and live (Supabase Realtime). Realtime also drives the **chat list**, so a
new message reveals a brand-new thread — and bumps existing ones with a fresh preview — without a
reload. Shortlist entries and interests are **post-bound**: they die
with the post when it closes or expires, and a post that is already closed/expired cannot be
shortlisted. Any thread already started persists independently of the post's expiry. The author
sees only an anonymous **"N interested"** count — no names, no notifications, until a chat actually
starts.

**Anonymity of posters.** While browsing — the deck, the list, and the Interested shortlist — the
author is **anonymous**: no handle is shown, and the deck/shortlist queries return **no author
handle at all** (it is never transmitted to a viewer). A handle is revealed inside a chat only
**after that person has replied** (sent at least one message); until then the thread shows
"Anonymous". This is display-agnostic: the rule is enforced by the queries, not just the UI.

**Safety.** A short acceptable-use policy, a **Report** button (queues to a table), and **Block**
(hides that user's posts and halts the thread). NSFW is **self-declared** by the author and hidden
from viewers who haven't opted in; an author who posts NSFW **without** tagging it is handled
reactively by **reports** — a post auto-hides after **3 distinct reports** pending review. Posting
is rate-limited.

**Expiry.** A scheduled job (or on-read filter) flips posts past their TTL to `expired`; expired
and closed posts never re-enter a deck.

## Key Design Decisions

| Decision           | Choice                                                                                                                                                     | Rationale                                                                                                                                                                                                                  |
| ------------------ | ---------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Backend & platform | Vite + React SPA + a small Node/Express API, backed by Supabase (Postgres, Auth, Realtime, RLS)                                                            | Greenfield, browser-first, login-gated target; Supabase is a browser SDK, so the SPA stays simple (no SSR/RSC or dual auth client), while the Node API hides the Mapbox token and is the future home for payment webhooks. |
| Identity & trust   | Pseudonymous by default; opt-in verification badge (deferred)                                                                                              | Preserves the board's low-friction, human character. MVP "verified" = confirmed email; phone OTP is the future badge that gates money.                                                                                     |
| Identity in the deck | Posters are anonymous while browsing — the deck and shortlist payloads carry no author handle; a handle is revealed in a chat only after that person has replied | Keeps the board favor-first and low-pressure: identity is earned through an actual conversation, not shown to idle browsers, and the handle is never transmitted to a viewer who has not been replied to.                  |
| Unread chats       | A per-(thread, user) read mark; a thread is unread when the other party has messaged since I last opened it. The list highlights unread rows and the Chats nav badges how many threads are unread | Unread is derived from one timestamp per participant, so it needs no message-level read receipts; the nav badge makes the signal reach you even when you are not on the Chats screen.                               |
| Conversation model | In-app chat by default; opt-in contact share gated behind verification (deferred)                                                                          | Only place reviews can attach to a verified interaction; keeps contact details accountable.                                                                                                                                |
| Interest → chat    | Right swipe = add to an "Interested" shortlist; a separate review step taps "Start chat", which opens a thread that is hidden from the other party until its first message                    | Keeps the swipe loop pure, lets users review/discard many posts before talking, stops every right swipe from pinging authors, and means a tap alone never signals — only a real message does.                              |
| Post model         | `text` (≤500 chars) + TTL + self-declared `nsfw`; no title, kind, or category                                                                              | One text box feels paper-note-natural; direction (request/offer) is a human negotiation; keeps the deck and schema minimal.                                                                                                |
| NSFW handling      | Author self-tag; hidden from non-opted-in viewers via a "Show NSFW" toggle; untagged NSFW handled by reports                                               | Self-tag is cheap; the community-report path covers under-tagging without building or running a classifier.                                                                                                                |
| Location           | Mapbox geocoding for **Local** posts; **store exact coordinates**, use only for filtering, never render                                                    | Exact address/location is shared by humans in chat, not by the app.                                                                                                                                                        |
| Reach model        | Posts are **Local** or **Remote**; deck has `Near me` / `Remote` / `All` mode chips                                                                        | The story's online boards reach further than physical ones; help isn't always place-bound. One swipe loop, distance just bypassed for Remote posts.                                                                        |
| Post browsing      | Same filtered set can be viewed as **Cards** (swipe) or a scrollable **List**                                                                               | Some people want to scan several posts at once and decide; the deck alone hides that. Cheap to add, same query.                                                                                                           |
| Language           | Post `lang` defaults to the author's profile language; the language filter is a **searchable multi-select over all ISO 639-1 languages**, defaulting to the viewer's languages ("Any language" to clear) | Global reach is only useful if you can read it; ~184 languages need a dropdown, not pills; an explicit default avoids a confusing "auto" mode. |
| Swipe persistence  | Store both skips and interests; skips never resurface (unless edited/reposted)                                                                             | Tinder-faithful; prevents repeat posts; interested is idempotent (adds to shortlist once).                                                                                                                                 |
| TTL                | Required, presets up to a hard 30-day max                                                                                                                  | "No post is immortal." Matches the ephemeral paper-note nature of the board.                                                                                                                                               |
| MVP auth           | Emailed one-time code                                                                                                                                      | Free, built-in; phone OTP costs money and is really the deferred verification badge. A code (not a link) is what makes sign-in work inside an installed PWA. Google OAuth and magic-link sign-in are deferred to the Capacitor/app-store path — they need real deep links to come back to the right context. |
| Message content    | **Text only**; no attachments                                                                                                                              | Keeps MVP surface minimal; Supabase Storage makes chat images cheap to add later, but they are deferred.                                                                                                                   |
| Chat encryption    | **Not end-to-end encrypted.** TLS in transit, encryption at rest at the host, and RLS restricting reads to the two participants — the server can read message bodies | E2EE would mean client-held keys (lost history on reinstall or a new device, so key backup that weakens the guarantee anyway) and would break the safety model: reports queue for human review, three reports auto-hide a post, and NSFW is handled reactively — all of which need to read the content. It also wouldn't hide metadata (who talks to whom, when). For a neighborhood help board, moderation is worth more than hiding bodies from the operator. Revisit only with a client-side "report this message, include the text" flow. |

## Integration Points

- **Supabase** — Postgres + PostGIS (geo filtering), Auth (emailed one-time code), Realtime (chat),
  Storage (reserved; unused in MVP — the intended home for future chat images), RLS (all access
  control), and `pg_cron` or an edge function for TTL expiry.

- **Mapbox** — forward geocoding (address → coordinates) and optional reverse geocoding
  (coordinates → area label). Called **only from the Node API** (server-side secret token); never
  from the browser.

- **Vite + React (SPA) and a small Node API** — Vite builds the static PWA shell (React Router,
  `vite-plugin-pwa`); a single Node/Express process serves that build **and** exposes
  `/api/geocode`, verifying the caller's Supabase JWT. In development, Vite proxies `/api` to the
  Node server, so the app is same-origin in both dev and prod (no CORS).

- **Contract that must not break:** RLS policies are the single source of truth for authorization;
  no client should ever receive another user's raw coordinates.

## Data & Schema

All tables carry RLS. Coordinates are stored as PostGIS `geography(Point)`; deck filtering uses
`ST_DWithin`. Entities:

- **profiles** — `id` (= auth uid), `handle`, `location geography(Point)`, `languages text[]` (ISO
  639-1 codes, ≥1, validated against the full ISO 639-1 set), `area_label`, `verified` (bool),
  `created_at`.

- **posts** — `id`, `author_id`, `text` (≤500 chars), `lang` (ISO 639-1), `nsfw` (bool, default
  false), `is_remote` (bool, default false), `area_label` (nullable), `location geography(Point)`
  (**nullable**; set for Local posts — prefilled from the author's profile, overridable — and null
  for Remote posts), `status` (`open`/`closed`/`expired`), `expires_at`, `created_at`,
  `updated_at`, `report_count`, `interested_count` (denormalized, anonymous). Geo index on
  `location`; index on `(status, expires_at)`; index on `(is_remote, nsfw, lang)` for the deck
  filters.

- **swipes** — `user_id`, `post_id`, `direction` (`interested`/`skipped`), `created_at`, unique
  `(user_id, post_id)`. `interested` = the user's shortlist entry; it is post-bound and is hidden
  once the post closes or expires.

- **threads** — `id`, `post_id`, `participant_a`, `participant_b`, `created_at`, unique
  `(post_id, participant_pair)`. Created only when a user taps **"Start chat"** on a shortlisted
  post; independent of the post's later expiry.

- **messages** — `id`, `thread_id`, `sender_id`, `body` (text only; no attachments in MVP),
  `created_at`.

- **reports** — `id`, `reporter_id`, `post_id`, `reason`, `created_at`.

- **blocks** — `blocker_id`, `blocked_id`, `created_at`.

**Migration / compatibility:** greenfield — no existing data, no migrations to reconcile.
Coordinates are nullable: Remote posts have none, and a Local post with a geocoding failure can
still be created (area text only).

## Non-Functional Requirements

- **Performance:** deck query (`Near me` and `Remote`) p95 < 300 ms at ~10k posts (geo + status +
  reach/language indexes); chat message delivery < 1 s. `Remote` is ranked by recency.

- **Security:** RLS on every table; raw coordinates returned only to their owner; the Mapbox token
  is **server-only** (proxied through the Node API, never shipped to the browser); per-user rate
  limits on posting and reporting. Remote posts reach all viewers, so rate limits are the MVP guard
  against spam reach (finer scoping deferred).

- **Chat is not end-to-end encrypted.** TLS in transit, encryption at rest by the host, and RLS
  restricting reads to the two participants — but message bodies are plaintext to the server, so the
  operator (and anyone with database or service-role access) can read them. This is deliberate; see
  the *Chat encryption* row in the decision table for why.

- **Observability:** Supabase logs + optional Sentry for client/server errors; no product analytics
  in MVP.

- **Backwards compatibility:** none required (greenfield).

## Error Handling

- **Geocode fails:** inline error, submit blocked; no silent coordinate drop.

- **Geocoder down:** allow the post as "area text only", coordinates nullable.

- **Realtime drops:** auto-reconnect and refetch the thread.

- **Post closed/expired while viewing:** refuse to shortlist it; show "no longer available".

- **Duplicate interest:** idempotent — the post appears in the shortlist exactly once.

- **Rollback:** a bad deploy rolls back on the hosting platform; schema changes are additive and
  reversible via Supabase migrations.

## Phasing

- **MVP:** auth (emailed one-time code; **no guest browsing**), profile + own location +
  **languages** (multi-select), create **Local or Remote** post (text/TTL/NSFW/lang; Local location
  prefilled from the profile and overridable via Mapbox geocode), browse as **Cards or List** with
  **`Near me` / `Remote` / `All` reach modes** + distance slider + **language multi-select filter** +
  **NSFW toggle**, **Interested shortlist + review tab (with nav count badge)**, "Start chat" →
  in-app chat, passive interest count for authors, report/block, installable PWA.

- **Public launch (see `ROADMAP.md` → Milestone 1):** **web push notifications** (VAPID, free, no
  Apple Developer Program), the install prompt, and CI. Web push reaches Android and desktop without
  an app store; **on iOS it requires the app to be installed to the Home Screen first** — in a Safari
  tab `Notification` doesn't exist.

- **Deferred (the enhancement list):** chat media (images), verification badge + structured gated
  contact-share, reviews/ratings, payments, **native push (APNs/FCM)**, native wrappers, post media,
  category/tag filters, map UI.

- **Deferred, with the Capacitor + app-store build:** **Google OAuth** and **magic-link sign-in**.
  Both hand you off to an external app and redirect back, which on iOS lands in Safari rather than an
  installed PWA — breaking the PKCE verifier and the stored session. A native wrapper registers real
  **deep links**, so both can return to the context that asked for them. Until then, sign-in is
  email-code only (`src/pages/Login.tsx`).

## Success Criteria

- [ ] A new user can sign up, set a city/location, and swipe through a deck of posts created by a
      second account; left and right swipes both persist (right lands in the Interested tab).

- [ ] The user can accumulate several Interested posts, discard some, and only then tap "Start
      chat" on one — at which point both users exchange messages live in a mobile-viewport browser
      session. The author sees an anonymous interest count before any chat starts.

- [ ] Posts past their TTL or manually closed no longer appear in any deck.

- [ ] An NSFW-tagged post is invisible in the deck until the viewer enables "Show NSFW".

- [ ] A user can create a **Remote** post (e.g., "review my SoundCloud track") that appears to
      viewers regardless of distance, while a **Local** post only appears within the distance
      slider — selectable via the `Near me` / `Remote` / `All` chips.

- [ ] The `Remote` deck respects the **language multi-select**: a viewer whose languages are `[el]`
      does not see an `en`-language Remote post until they add `en` or choose **Any language**, and a
      post's language defaults to its author's profile language.

- [ ] The same filtered posts can be viewed as **Cards** or as a scrollable **List**.

- [ ] The **Interested** bottom-nav item shows a live count badge equal to the shortlist size.

- [ ] No screen is reachable without an account (no guest/anonymous browsing).

- [ ] The app is installable as a PWA and renders an offline shell on reload.

- [ ] No client ever receives another user's raw coordinates.

- [ ] No client receives a post author's handle while browsing: the deck and shortlist return no
      handle, and a handle becomes visible in a chat only after that person has replied.

## Open Questions

None. All decisions above are settled; `/make-plan` may proceed.
