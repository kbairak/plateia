# Design: Account Suspension and Ban Moderation

## Problem Statement

Moderators can resolve report cycles and hide/restore reported content, but cannot stop a user whose
behavior requires an account-level restriction. The only remaining option is manual database work
without a shared state model, enforcement helper, or auditable workflow.

This increment adds suspend/lift and ban/unban for users behind reported content. Restrictions use one
database-authoritative current standing, fully lock the account, and leave existing content separately
moderated.

## Goals

- An active allowlisted moderator can suspend a report-linked author/sender for 1–30 days, lift an
  active suspension, ban a user indefinitely, and unban them.

- The same audited operations work from existing open-cycle details and through Studio with
  transaction-local moderator claims.

- Restricted users lose normal authenticated reads and writes on the next server request, including
  direct table reads, RPC calls, and RLS-gated realtime reads. Existing sessions receive no bypass.

- Suspension expires automatically through request-time evaluation; ban persists until unban. No cron
  or Auth Admin synchronization is required.

- Restricted users see a localized blocked screen with current standing, expiry where applicable,
  sign-out, account deletion, and an explicit access recheck. They never fall through to onboarding.

- Existing posts, messages, threads, reports, and report cycles retain their current visibility and
  state. Restriction never hides content or resolves cycles automatically.

- Every actual transition is serialized, validated, and recorded atomically in the existing private
  moderation-action log. Invalid/stale actions create no audit row.

## Out of Scope

- Read-only suspension or a different lockout model for suspension versus ban.
- Automatic hiding/deletion of the user's content, account deletion by moderators, or automatic cycle
  resolution.
- Restriction of users who are not post authors/message senders behind at least one current or
  historical report cycle.
- Restriction of the acting moderator or any currently allowlisted moderator.
- General user search, user-management screens, account/activity timelines, or closed-cycle browsing.
- Warning/reporter email, appeals, in-app notification center, or delivery analytics.
- Supabase Auth Admin ban mirroring, JWT revocation workflows, or dual-write account state.
- Moderator tiers, granular permissions, or moderator-management UI.
- Custom durations outside the 1–30 day dropdown, scheduled future restrictions, or automatic periodic
  enforcement.
- Generic audit-history screens, backfills, report-data resets, or legacy user-standing migration.
- Realtime blocked-state push; restriction applies on the next denied request/status recheck.

## Proposed Solution

### Current standing model

A private per-account restriction record represents the single current restriction. Missing record
means active. One current restriction replaces older standing:

- **Suspend** sets/replaces a suspension whose expiry is `now() + selected whole days`.
- **Ban** replaces any current suspension with an indefinite ban and clears suspension expiry.
- **Lift** removes a currently active suspension.
- **Unban** removes a current ban and returns directly to active; it never revives an older suspension.

Suspension expiry is evaluated when standing is read/enforced. An expired suspension is treated as
active even if its row remains stored; no scheduled deletion job is required.

Valid transitions are deliberately narrow:

- Active or currently suspended → suspend with a new expiry computed from the new action time.
- Active or currently suspended → ban.
- Banned → must unban before a new suspension can be applied.
- Lift only a currently unexpired suspension; unban only a current ban.
- Repeating/no-op actions, lifting active/expired accounts, or unbanning active/suspended accounts
  fails without changing state or writing audit records.

### Eligible targets and access

Restriction targets are limited to users who authored a post or sent a message referenced by at least
one current or historical report cycle. This permits later Studio actions after a cycle closes while
preventing arbitrary account enforcement.

The action RPC revalidates that report-cycle linkage for every call. The acting user must currently be
allowlisted and unrestricted. Self-restriction and restriction of any currently allowlisted moderator
are rejected. Removing another moderator's allowlist access first, if ever needed, stays a separate
manual SQL operation.

The existing moderation read payload adds the post-author/message-sender user ID, current standing,
and `suspended_until` where applicable. It does not add target email addresses or unrelated account
data. Open-cycle details use this state to show current standing and the appropriate action controls.

### Moderation UI and Studio

Existing open post/message cycle details gain:

- **Suspend account** with a required whole-day dropdown covering 1–30 days, defaulting to 1 day.
- **Lift suspension** while the account is actively suspended.
- **Ban account** for active/suspended users, with confirmation that the ban is indefinite.
- **Unban account** while banned.

Confirmations explain that the account will be fully locked and existing content will not be changed.
Lift/unban confirmations explain immediate restoration of eligibility. Pending actions disable relevant
controls and there are no optimistic updates:

- Success refreshes the current cycle and standing from the server.
- Restriction does not close or remove the open cycle.
- Failure leaves current data visible and shows an inline action-specific error.
- Revoked moderator access clears moderation data and shows existing NotFound behavior.

Studio uses the same RPCs with transaction-local moderator JWT claims. No actor parameter or separate
trusted bypass function exists. Raw restriction table edits are unsupported because they bypass
validation, locking, and audit.

### Full lockout enforcement

Suspended and banned users receive the same full lockout behavior. The only allowed account operations
are:

- Read their own current standing and expiry.
- Sign out locally.
- Delete their own account.

Every normal authenticated RPC checks current standing, including reads and mutations. Direct
user-data read policies also deny restricted accounts, preventing bypass through PostgREST and
RLS-gated realtime reads. `SECURITY DEFINER` RPCs do not rely on RLS alone.

A shared standing helper is used by RPCs/policies so expired suspension and indefinite ban cannot drift
between surfaces. The helper reads private restriction state without exposing actor or audit metadata.
Client-facing functions perform explicit authentication before standing checks; internal background
jobs, triggers, and maintenance operations without an end-user JWT must not be accidentally blocked by
this feature.

Existing content and other users' behavior remain unchanged. Other participants can continue to see
and interact with content according to current rules; the restricted user simply cannot participate or
read it while locked.

### Restricted client experience

Authentication/profile initialization checks standing before normal profile and onboarding routing:

- Active users follow current profile/onboarding behavior.
- Restricted users see a blocked screen before normal app or moderation surfaces.
- Profile/RPC failures are not silently converted to onboarding when they represent restriction.
- A restriction beginning mid-session switches to the blocked screen on the next denied response.

The blocked screen is localized in English and Greek and displays:

- Whether the account is suspended or banned.
- Suspension expiry when applicable.
- **Check access**, which re-reads standing and returns to normal routing after expiry/lift/unban.
- Sign-out and account deletion.

Sign-out always completes locally even if best-effort push-subscription cleanup fails because normal
RPC access has already been denied. No realtime account-standing channel is added.

### Transitions, audit, and deletion

Moderator actions serialize per target account, lock/revalidate target standing, and perform the state
change and audit insert atomically. Only actual transitions are recorded.

The existing private moderation-action log is extended with a retained target user ID and action types
for suspend, lift suspension, ban, and unban. Resulting state includes current standing and expiry
where relevant. No freeform reason, content snapshot, reporter details, or general activity data is
added.

Restriction records disappear if the auth user is deleted. Audit rows retain the target user ID
without a cascading foreign key; moderator actor becomes null on moderator deletion. Existing content,
report, and thread deletion cascades remain unchanged.

Audit insertion failure rolls back the standing mutation. No audit timeline/read UI is added.

### Migration and rollout

The change is additive after current migration `0015`. Existing users start active, with no data reset
or backfill. Existing moderation actions/report data remain valid.

There is no separate feature flag. Rollback or revoking moderator access does not clear restrictions;
lift/unban restricted users before intentionally disabling enforcement, or restore operator allowlist
access temporarily.

New blocked-screen strings use the normal English/Greek catalog and unreviewed Transifex workflow.
Moderation controls and errors remain internal English outside catalogs.

## Key Design Decisions

| Decision | Choice | Rationale |
| --- | --- | --- |
| Restriction model | Full lockout for suspend and ban | One shared deny path across many RPC/RLS surfaces |
| Current standing | One restriction replaces older standing | Avoids unban revealing an unexpected older suspension |
| Suspension length | Whole-day dropdown from 1–30 days, default 1 | Small bounded input with predictable duration |
| Ban duration | Indefinite until unban | Explicit account-level enforcement |
| Expiry | Computed with `now()` during requests | No cron or scheduled cleanup dependency |
| Target scope | Authors/senders behind current or historical report cycles | Investigation-led actions without a user browser |
| Moderator targeting | Reject self and current allowlisted moderators | Prevents accidental lockout of moderation access |
| Existing content | Leave unchanged | Content and account actions stay independently reversible |
| Authentication | DB authoritative; no Auth Admin mirror | Avoids dual-write drift and session revocation complexity |
| Server coverage | Every normal authenticated RPC plus direct-read RLS | Definer functions and direct reads otherwise bypass lockout |
| Allowed restricted operations | Self-standing, sign-out, account deletion | Supports account control without exposing normal data |
| Client routing | Standing checked before profile/onboarding | Prevents restricted users being misrouted to onboarding |
| Restriction updates | Next denied request or explicit access recheck | No new realtime channel needed |
| Transitions | Serialized per account; invalid/no-op actions rejected | Prevents duplicate audits and ambiguous overwrites |
| Audit | Atomic action rows with retained target ID and null actor on deletion | Minimal accountability while preserving deletion behavior |
| Migration | Additive, no reset/backfill, no feature flag | Existing users and moderation data remain valid |

## Integration Points

- **Moderator allowlist and action RPCs**: Reuse allowlist membership checks, transaction-local Studio
  identity, explicit function privileges, pinned `search_path`, and atomic audit patterns.

- **Moderation read/inbox payload**: Add post-author/message-sender standing and target user ID;
  render current status and Suspend/Lift/Ban/Unban controls in existing cycle details.

- **Account restriction state**: Add private current-standing storage and helper usable by both RPCs
  and RLS without exposing actor/audit data.

- **Authenticated RPC surface**: Apply the helper to all normal profile/post/swipe/chat/report/block/
  notification/moderation reads and mutations. Exempt only self-standing and account deletion.
  Internal maintenance functions without a user JWT retain current behavior.

- **Direct table policies/realtime reads**: Deny restricted users' direct profile/post/thread/message
  reads and RLS-backed realtime access. Keep message insert and normal users' rules otherwise intact.

- **AuthProvider/router**: Add explicit standing state before profile/onboarding routing, handle
  mid-session denial, and expose blocked/sign-out/delete/check-access flows without login loops.

- **Sign-out and push cleanup**: Preserve local sign-out even when restricted cleanup RPCs fail.

- **Audit log**: Add target-user ID and account action types/shape constraints while retaining current
  post/message/cycle records.

- **Localization**: Add normal blocked-screen English/Greek strings and push them unreviewed to
  Transifex; moderation console remains English-only.

- **Tests**: pgTAP for helper/RPC/RLS coverage, transitions, expiry, target rules, audit, deletion, and
  concurrency; Vitest for auth/moderation UI state; Playwright for real restricted-user and moderator
  flows. Existing suites must remain green.

## Data & Schema

- **Account restriction record**: Private row keyed by user ID with current kind
  (`suspended`/`banned`), nullable `suspended_until`, actor/update metadata, and checks ensuring
  suspension has a future expiry while ban has none. Absence means active. Row disappears on user
  deletion.

- **Standing helper**: Central server-side evaluation returning active for no row or expired
  suspension, suspended for unexpired suspension, and banned indefinitely. Private state remains
  inaccessible to direct client roles.

- **Moderation actions**: Add nullable retained `target_user_id` with no cascading FK, new action
  types for account transitions, updated shape checks, and lookup index. Existing cycle/post/message
  rows remain valid. Actor reference is nullable with `ON DELETE SET NULL`.

- **Moderation read payload**: Target user ID, current computed standing, and expiry only; no target
  email or unrelated account information.

- **Migration compatibility**: Additive after `0015`; no report-data clear, no current-user backfill,
  no edits to applied migrations. All existing users are active by default.

## Non-Functional Requirements

- **Performance**: Standing checks use primary-key lookups and no full-table scans. No new background
  jobs or realtime channels.

- **Security**: Every action checks current allowlist and target linkage; every normal request checks
  current standing. Self/moderator targets are denied. No caller-supplied actor or bypass RPC.

- **Privacy**: Restricted users see only their own standing. Normal/moderation responses never expose
  target email, actor/audit metadata, exact coordinates, or unrelated account fields.

- **Integrity**: Per-account serialization plus atomic state/audit writes prevents duplicate or partial
  transitions. Expiry semantics are consistent across every surface.

- **Observability**: Existing moderation-action log and error logging are sufficient; no analytics.

- **Accessibility**: Confirmations, duration dropdown, pending states, inline errors, and blocked-screen
  controls are keyboard operable with focus management and non-color-only labels.

- **Backwards compatibility**: Existing content, cycles, reports, threads, and normal account behavior
  remain unchanged until restriction. Existing authentication and account deletion continue to work.

## Error Handling

- **Unauthenticated/non-moderator/revoked/restricted moderator**: Action denied with no state or audit
  change. Restricted moderators receive blocked-screen behavior, not a moderation data response.

- **Self/current-moderator target**: Reject with a specific target error and no audit row.

- **Unknown/deleted/unlinked user**: Reject as unavailable/not report-linked; do not create restriction
  or audit records.

- **Invalid duration/transition**: Reject non-integer/out-of-range days, ban/suspend conflicts,
  lift/unban wrong state, and duplicate/no-op actions. UI shows inline failure and refreshes current
  standing where appropriate.

- **Concurrent moderator transitions**: Per-account lock serializes actions; losing stale action gets
  an error rather than silently overwriting newer standing or adding duplicate audit.

- **Restricted normal request**: Return common `account_restricted` denial and no data. Client fetches
  self-standing for exact kind/expiry and switches to blocked screen.

- **Expiry/lift/unban**: Next eligible request succeeds; blocked-screen Check access rechecks current
  standing and returns to normal routing if active.

- **Audit failure**: State change rolls back. UI does not claim success.

- **Network/client failure after commit**: No optimistic state. Refresh reveals authoritative standing;
  repeating an applied transition may produce a stale-action error handled by refreshing.

- **Push cleanup failure during sign-out**: Continue local sign-out regardless.

- **Rollback**: UI/access rollback does not clear standing. Lift/unban before disabling enforcement;
  additive schema/audit may remain.

## Phasing

- **MVP**: Complete suspend/lift/ban/unban slice—private standing/helper, full RPC/RLS lockout,
  report-linked target rules, moderator payload/actions/confirmations, Studio runbook, audit/locking,
  blocked-screen client flow, localization, and tests.

- **Deferred**: Read-only suspension, arbitrary user actions/search, content mass-takedown, email,
  appeals, moderator tiers, Auth Admin synchronization, audit timelines, realtime standing updates,
  and all other exclusions.

## Success Criteria

- [ ] A moderator can suspend/lift/ban/unban a report-linked author/sender from open-cycle details and
      Studio; state, actor, and one atomic audit row reflect each actual transition.

- [ ] Self/current-moderator targets, arbitrary users, invalid durations, wrong-state actions, and
      non-moderator/revoked calls are rejected without state/audit changes.

- [ ] Suspension expires automatically through request-time checks; lift/unban restores eligibility;
      banning replaces suspension and unban never revives it.

- [ ] Restricted users are denied normal authenticated RPCs and direct table/realtime reads on the
      next request, including existing sessions; background jobs without end-user JWT are unaffected.

- [ ] Restricted users see localized blocked UI before onboarding with exact standing/expiry,
      Check access, sign-out, and account deletion. Sign-out completes even if cleanup fails.

- [ ] Restrictions do not hide content, close/resolve cycles, change message/report/thread state, or
      affect other users' normal behavior.

- [ ] Open-cycle target details expose current standing and drive correct action controls with
      confirmation, pending, inline failure, server refresh, and no optimistic updates.

- [ ] Account transitions serialize per user and audit atomically; restriction rows cascade on user
      deletion while audit target IDs survive and actor nulls on moderator deletion.

- [ ] Existing users start active with an additive migration and no reset/backfill; normal blocked
      strings exist in English/Greek and are pushed unreviewed to Transifex.

- [ ] `make fmt-sql`, `make check`, `make db-seed && make db-test`, `make e2e`, and `make build` pass.

## Open Questions

None.
