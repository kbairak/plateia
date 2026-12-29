# Design: Message notifications (web push)

## Problem Statement

Plateia only tells you about a message while the app is open. Anyone waiting on a reply has to keep
checking, which is the opposite of the low-friction, humane thing the product is going for — the
whole point of a help board is that help reaches you, not that you keep polling for it.

**Who is affected:** both roles in a conversation. The post's author when a chat starts, and the
responder when the author replies. The same rule applies to both; there is no privileged side.

**Why now:** the app is otherwise feature-complete for a public launch, notifications are free on
the web (no app store, no Apple Developer Program), and they are the main reason to install the PWA
at all on Android.

## Goals

- A signed-in user who has turned notifications on receives a notification when the **other**
  participant sends a message, whether the app is open, backgrounded, or closed.

- Tapping a single-thread notification opens **that conversation**; tapping a multi-chat summary
  opens **Chats**.

- Unread state stays consistent across in-app, badge, and notification surfaces — one model, not
  three.

- The feature is free to run and needs no third-party service, no app store, and no paid account.

## Out of Scope

Aggressively excluded so the implementation plan cannot creep:

- **Interest or digest notifications.** The author's "N interested" count stays anonymous and
  silent until a chat actually starts; that is a deliberate product invariant, not an oversight.

- **Native push (APNs/FCM).** That belongs to the Capacitor milestone. This design must leave the
  transport swappable, so that becomes a sender change rather than a rewrite.

- **The install prompt.** A separate feature with its own todo. This design only _depends_ on it.

- **Notification actions** (replying from the notification) and per-thread mute.

- **Notification preferences beyond a single on/off**, including a "hide message preview" setting.

- **Delivery or read receipts, open-rate analytics, and any scheduled or batched sending.**

- **Background sync.** Safari does not support it, so nothing is queued while offline.

- **Unsubscribing a device the user has abandoned.** Dead subscriptions are handled by ageing out,
  not by cleanup.

## Proposed Solution

A message is inserted → Postgres decides who should be told and what they should be told → a
stateless Edge Function delivers it.

**1. Subscribing.** In Settings there is a notifications toggle. It is only _offered_ when the app
is installed, because in a Safari tab the `Notification` interface does not exist and no request is
possible; when it is unavailable the toggle says so rather than failing silently. Turning it on
asks for permission **from that tap** (the only moment browsers allow), subscribes the device with
the app's VAPID public key, and stores the subscription. Turning it off unsubscribes and forgets
it. Signing out does the same, so a shared device never receives the previous user's messages.

**2. Deciding.** A trigger on `messages` INSERT, defined in a migration, asks one question: is
there another participant in this thread who has a live subscription? If so it calls the dispatch
endpoint over HTTP (`pg_net`), passing the recipient's subscriptions along with the message
metadata. The trigger is fire-and-forget: the message is committed regardless of what happens next.

**3. Delivering.** A stateless Supabase Edge Function (`push-dispatch`) validates a shared secret,
then posts to each subscription's push service using the VAPID keys. It holds **no database
credentials at all** — it is a pure function from "here are subscriptions and a message" to "here
are the delivery outcomes".

**4. Reacting.** A service worker receives the push and maintains **one summary notification**
keyed by a fixed tag, replacing the previous one as new messages arrive. With exactly one unread
thread it shows the sender's handle and a truncated preview, and tapping it opens that thread. With
two or more unread threads it shows `X unread chats` with `Latest from @handle: <preview>` as the
body, and tapping opens the Chats list. It sets the app badge from the unread-thread count carried
in the payload, so the badge is right without a network round-trip. If a client is already focused
on that thread, the notification is suppressed; opening Chats or a thread clears any lingering
summary.

**5. Staying fresh.** Every app open with the toggle on re-saves the subscription, refreshing its
`last_seen`. The trigger only considers subscriptions seen recently, so devices that uninstall
simply stop being notified — no cleanup path needed, and no dead rows to prune synchronously.

### Why the sender is stateless

The obvious implementation has the dispatch function read the recipient's subscriptions from the
database. That requires the **service-role key**, the one credential that bypasses every RLS policy
in the app — so a compromise of the dispatch function would quietly defeat the coordinate rules,
the handle-hiding rules, and everything else this codebase has been careful about.

Instead the _database_ decides and the _dispatch function_ delivers. The "who gets notified" rules
live in SQL next to the participant, block and unread logic they depend on, where pgTAP can test
them; the delivery path is a pure handler that Vitest can test. The god key never enters the
dispatch function.

## Key Design Decisions

| Decision                     | Choice                                                                                                                                                                                    | Rationale                                                                                                                                                                                                                                                    |
| ---------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| What triggers a notification | **Chat messages only** — a message in a thread I'm a participant of, from the other participant                                                                                           | One rule covers both "a chat started" and "they replied". Keeps the author's interest count anonymous and silent, and leaves interest/digest notifications purely additive later.                                                                            |
| Where the send happens       | **Supabase Edge Function `push-dispatch`**, invoked by a `pg_net` trigger added in a migration                                                                                            | Same Supabase runtime as the rest of production; the trigger is reproducible on `db:reset` and testable with pgTAP, and the stateless sender has one pure handler test story.                                                                                |
| Blast radius of the sender   | **Stateless** — no database credentials; the trigger passes the subscriptions                                                                                                             | Keeps the service-role key out of the application entirely, and puts the notification rules where the equivalent rules already live. Costs only immediate pruning, which ageing out makes unnecessary.                                                       |
| Permission surface           | **A Settings toggle only**                                                                                                                                                                | Permission is a one-shot resource; the nav badge already signals waiting messages. A nag spends the prompt for less than an intentional tap does.                                                                                                            |
| Dispatch configuration       | **Supabase Vault** (URL + shared secret), read by the trigger's `SECURITY DEFINER` function                                                                                               | The only store in this stack designed for secrets; keeps the credential out of anything the app can read. Local seed keeps `db:fresh` reproducible; hosted Vault is configured manually.                                                                     |
| Notification content         | **One summary notification** — sender handle + preview for one unread thread; `X unread chats` with `Latest from @handle: <preview>` for multiple; suppressed when focused on that thread | One notification is less noisy and avoids stacking. Showing the handle is consistent with the existing rule that a reply reveals it — a notification _is_ the reply. Lock-screen exposure is accepted for now; a "hide preview" toggle is a clean follow-up. |
| Subscription lifecycle       | Toggle on → subscribe + upsert by **endpoint**; off or **sign-out** → unsubscribe + delete; every app open refreshes `last_seen`                                                          | Endpoint-keyed upsert avoids duplicate rows when a browser re-issues a subscription. Deleting on sign-out is the one privacy leak this feature could otherwise introduce. The `last_seen` refresh is what makes ageing out work.                             |
| Delivery guarantees          | **Best-effort, no retry queue**                                                                                                                                                           | The message insert must never block or fail because notifications are down. The badge and in-app realtime still carry the signal, so a lost notification is tolerable.                                                                                       |
| Client write path            | **Two RPCs** (`save_push_subscription`, `delete_push_subscription`)                                                                                                                       | Matches the app's RPC-first write pattern, and lets RLS stay enabled with no policies — RPC-only — exactly like `thread_reads`.                                                                                                                              |
| VAPID keys                   | Treated as **permanent**                                                                                                                                                                  | A subscription is bound to the key that created it, so rotating means asking every device to re-subscribe. Worth writing down before someone rotates casually.                                                                                               |

## Integration Points

- **`app/vite.config.ts`** — the PWA plugin must move from `generateSW` to `injectManifest`,
  because generated workers cannot host `push` or `notificationclick` handlers. **Contract that
  must not break:** the existing precache globs, `navigateFallback`, the `/api/` denylist, and the
  rule that authenticated responses and coordinates are never cached all have to survive the move
  into a hand-written worker.

- **A new hand-written service worker** — owns the push and notification-click handlers and the
  badge.

- **`app/src/pages/Settings.tsx`** — the toggle, and the "not available until installed" state.

- **`app/src/lib/api.ts`** — the two RPC calls plus the subscribe/unsubscribe client helpers.

- **`app/src/app/AuthProvider.tsx`** — sign-out must also unsubscribe and delete the row.

- **`app/supabase/functions/push-dispatch/`** — the stateless Edge Function: a Deno wrapper with
  VAPID secrets and a pure request handler. It owns the outbound push secret; no database access.

- **`app/supabase/migrations/`** — the new table, the RPCs, the trigger, the `pg_net` extension,
  and the ageing job.

- **Contracts that must not break:** RLS stays the single source of truth for authorization (the
  dispatch function never gains database access); the handle-hiding and coordinate rules are
  unchanged; the message insert is never coupled to notification success.

**Dev-only constraint worth verifying early:** the trigger makes the Postgres _container_ call the
local Edge Functions gateway over HTTP. On Docker Desktop that is `host.docker.internal:54321`; if
that proves awkward, use the Supabase Docker network's internal Kong address or the host LAN
address. Production has no such problem, since the hosted Edge Function is already publicly
reachable.

## Data & Schema

**New table `push_subscriptions`** — one row per device:

| Column                    | Notes                                                                        |
| ------------------------- | ---------------------------------------------------------------------------- |
| `user_id`                 | owner, cascades with the user                                                |
| `endpoint`                | the push service URL; **unique** — the upsert key                            |
| `p256dh`, `auth`          | the client's encryption keys, as issued by the browser                       |
| `platform`                | `web` today; exists so the native transport can be added without a migration |
| `created_at`, `last_seen` | `last_seen` drives the ageing rule                                           |

RLS enabled with **no policies** — the table is reachable only through the two RPCs.

**Two RPCs:** `save_push_subscription` (upsert keyed on endpoint, refreshing `last_seen`) and
`delete_push_subscription` (by endpoint, scoped to the caller).

**Vault entries:** the dispatch URL and the shared secret, seeded locally via the local seed so
`db:fresh` reproduces them; hosted values are configured manually.

**Trigger on `messages` INSERT**, `SECURITY DEFINER`, which:

1. finds the other participant(s) in the thread, excluding the sender, and honouring existing block
   rules;

2. selects their subscriptions seen within the ageing window;

3. if any exist, posts the message metadata and those subscriptions to the dispatch endpoint.

**Payload contract (trigger → dispatch function):** thread id (for the deep link), sender handle, a
truncated message body, the recipient's unread-thread count (for badge and summary), and the
recipient's subscriptions with their keys. No user ids beyond what delivery needs.

**Ageing job:** a `pg_cron` job (following the existing `plateia_expire_posts` pattern) deletes
subscriptions not seen in N days. Start at 30.

**Backwards compatibility:** purely additive. No existing table changes, so an older client simply
never subscribes and behaves exactly as it does today.

## Non-Functional Requirements

- **Performance:** the trigger must not affect message-insert latency — it is fire-and-forget, and
  dispatch cost is proportional to the recipient's device count (typically one). No impact on deck
  or chat queries.

- **Security:** the dispatch endpoint is internal and authenticated only by a shared secret, so it
  must be treated as privileged and rate-limited; no database credentials in the dispatch function;
  no message bodies, endpoints or keys in logs; the Vault credential is the only new secret, and
  the service-role key is explicitly _not_ introduced.

- **Observability:** log one summary per dispatch — subscription count and per-subscription
  delivery status — with no content. Failures are visible in the Edge Function's logs and Supabase
  logs. No product analytics, consistent with the rest of the app.

- **Backwards compatibility:** additive only; nothing existing changes shape.

## Error Handling

| Failure                              | Behaviour                                                                                            |
| ------------------------------------ | ---------------------------------------------------------------------------------------------------- |
| Push service rejects or times out    | Logged, not retried. The notification is lost; the badge and in-app realtime still work.             |
| Endpoint is gone (`404`/`410`)       | Left alone; it ages out.                                                                             |
| The dispatch function is unreachable | The message still commits; the notification is lost. Never a failed insert.                          |
| Missing or wrong shared secret       | `401`/`403`, logged, no delivery.                                                                    |
| Permission denied, or revoked later  | The toggle reflects reality on load by checking both permission state and any existing subscription. |
| The user is looking at the thread    | Suppressed in the service worker; the message is already on screen.                                  |
| VAPID keys lost or rotated           | Every subscription is invalid; all devices must re-subscribe. Treated as a break-glass event.        |

**Rollback:** the feature is additive and inert when off. Disabling the trigger (a migration) or
clearing the Vault entries stops all notifications immediately; the table can be dropped without
touching any other feature.

## Phasing

- **MVP:** the service-worker refactor (preserving current caching exactly), the
  `push_subscriptions` table with its two RPCs, the Vault-held dispatch configuration, the `pg_net`
  trigger, the dispatch endpoint and sender, the Settings toggle (installed-only), the single
  summary notification, the badge driven by the payload's unread-thread count, deep-link-on-tap,
  sign-out cleanup, and the `last_seen` refresh plus the ageing job.

- **Deferred:** the "hide preview" toggle, notification actions, per-thread mute, delivery
  analytics, and the native APNs/FCM transport with the Capacitor build.

## Success Criteria

- [ ] **pgTAP:** a message INSERT enqueues exactly one dispatch carrying the recipient, thread id
      and body — and none for the sender.

- [ ] **pgTAP:** a message from a blocked participant, or to a recipient with no subscription
      inside the ageing window, enqueues nothing.

- [ ] **Vitest:** the dispatch handler rejects a missing or incorrect shared secret, and with a
      stubbed push service attempts every subscription in the payload and reports per-subscription
      outcomes.

- [ ] **Vitest:** no message body, endpoint, or key appears in log output.

- [ ] **E2E/inspection:** turning the toggle off, and signing out, both remove the row.

- [ ] **Manual, on a real phone:** installed on iOS, notifications enabled, a message from another
      account **with the app closed** arrives and tapping it opens that thread; with multiple
      unread threads, one summary notification replaces the previous one, says how many chats are
      unread, and tapping it opens Chats; the badge shows the unread-thread count; opening a thread
      clears it.

- [ ] **Manual:** the offline shell is unchanged after the service-worker refactor — a production
      build still renders the shell on reload and never caches authenticated responses.

## Open Questions

None — local container-to-functions gateway reachability is verified in the plan before trigger
implementation.
