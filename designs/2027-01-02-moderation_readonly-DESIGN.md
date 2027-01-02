# Design: Read-only Open Reports Inbox

## Problem Statement

Plateia already stores post and message reports in report cycles, but moderators can inspect them
only through Supabase Studio/SQL. There is no focused view for answering “what needs attention, and
why?” with the reported content and enough conversational context to understand it.

The first moderation feature will be a hidden, read-only `/moderation` inbox for a small trusted
team. It will support triage only; enforcement and report-cycle closing remain in Supabase Studio.

## Goals

- An authenticated, allowlisted moderator can open `/moderation` and inspect every currently open,
  non-empty post or message report cycle without writing SQL.

- Moderators can inspect reported content, individual reports and reporter handles, linked-post
  context, and a bounded window of messages surrounding each reported message.

- Open cycles are ordered oldest first and returned in keyset-paginated pages of 20.

- Signed-in non-moderators receive the same Not Found experience as an unknown route such as
  `/gibberish`. Unauthenticated visitors to `/moderation` are redirected to `/` and then follow the
  existing authentication flow.

- Every moderation RPC independently enforces moderator access. Non-moderators cannot retrieve
  moderation data by calling the RPC directly.

- The feature is read-only and does not change existing reporting, post, message, chat, account, or
  enforcement behavior.

- Direct production visits and refreshes at `/moderation` serve the SPA.

## Out of Scope

- Resolving, dismissing, or closing report cycles.

- Hiding, restoring, or deleting posts or messages.

- Warnings, reporter replies, email, or an email outbox.

- Account suspension, bans, or other account-standing changes.

- Moderation action audit records or a general activity/event log.

- Full chat history, a full-history expansion control, or a general chat browser.

- Search, filters, alternative sorting, saved views, or realtime subscriptions.

- Separate Posts, Chats, or Users sections and separate detail routes.

- Moderator management UI; allowlist grants and revocations remain manual SQL.

- Changes to normal user-facing post, message, chat, or reporting behavior.

- Historical snapshots, backfills, retention changes, or reconstruction of deleted reports/content.

- Analytics and moderation metrics.

- Localization of the internal moderation screen or adding its strings to Transifex.

- Moderator tiers or capability-specific permissions.

## Proposed Solution

### Access and routing

A private moderator allowlist identifies trusted users. Grants and revocations are performed
manually in SQL. The allowlist table has no client read or write privileges.

`/moderation` is a standalone route outside `AppLayout`. It has no mobile navigation, header, FAB,
or other normal app chrome, and there are no links to it in normal navigation.

Access behavior is deliberate:

- An unauthenticated visitor to `/moderation` is redirected to `/`. The existing `/` route
  navigates to `/deck`, after which the existing protected routing sends an unauthenticated visitor
  to `/login`. No return-to-moderation path is preserved.

- A signed-in non-moderator receives the existing Not Found screen, matching an unknown path such
  as `/gibberish`; they are not redirected to `/deck`.

- Existing profile/onboarding guards remain unchanged.

- Direct RPC calls by non-moderators fail with an access-denied error regardless of what the UI
  shows.

- Revoking an allowlist row prevents subsequent RPC reads.

The production SPA redirect allowlist includes `/moderation`, so a direct request reaches the
client router rather than returning the host's 404.

### Inbox

The single screen lists open report cycles that have at least one remaining report and an existing
post or message target. Closed cycles and empty cycles left behind by reporter deletion are
omitted.

Cycles are ordered by `opened_at` ascending with a stable unique tiebreaker. Each page contains 20
cycles and uses keyset pagination through a Load more control. A manual Refresh action reloads the
inbox; there is no realtime subscription.

Rows expand inline. There are no separate detail routes.

For every cycle, the moderator can inspect:

- Cycle ID, target kind, target ID, open timestamp, and current report count.

- Each report's reporter handle, reason code, details, and creation timestamp.

- Copyable cycle and target IDs for follow-up in Studio. Message cycles also expose the linked
  thread ID for the same purpose.

Reporter email addresses, reporter user IDs, exact coordinates, and unrelated account data are
never included.

### Post targets

A reported post displays its full text, author handle, language, NSFW flag, area label, lifecycle
status, and creation timestamp. Exact coordinates are not exposed.

The existing target row is read at request time. No snapshot is captured when a report is
submitted.

### Message targets and surrounding context

A reported message displays its full body, sender handle, creation timestamp, linked thread ID, and
a linked-post excerpt. The reported message is clearly highlighted.

The detail also contains up to five earlier and five later messages from the same thread, ordered
by message timestamp with a stable tiebreaker. Each context message includes its body, sender
handle, and timestamp. The window is evaluated against currently stored messages when the moderator
reads it; it is not a snapshot of the thread at report-submission time. Messages later than the
report itself may therefore appear when they fall inside the five-after window.

There is no control to fetch beyond this bounded window and no general participant or chat history
browser.

### Copy and presentation

The moderation screen is English-only. Its strings live inside the moderation code area and are not
added to the normal locale catalogs or Transifex. The hardcoded-copy test receives a narrowly
scoped exclusion for that area.

Existing login, onboarding, and Not Found screens retain their current localized behavior.
Moderation content is rendered as untrusted text with normal output escaping.

### Errors and loading

The screen has explicit loading, empty, and retryable error states. A transient fetch failure
preserves already-loaded rows and does not replace them with an empty inbox. Access denial is
handled separately from transient failure and produces the Not Found experience for a signed-in
non-moderator.

If reports or targets disappear between requests because of existing deletion cascades, subsequent
reads simply omit them; no restoration or historical reconstruction is attempted.

## Key Design Decisions

| Decision                         | Choice                                                   | Rationale                                                                                    |
| -------------------------------- | -------------------------------------------------------- | -------------------------------------------------------------------------------------------- |
| Feature boundary                 | Read-only open-report triage                             | Delivers visibility without introducing moderation mutations or changing normal app behavior |
| Target scope                     | Both post and message report cycles                      | Uses the existing shared report-cycle model and covers both current report entry points      |
| Access model                     | Private single-role allowlist managed in SQL             | Appropriate for a small trusted team; avoids moderator-management UI                         |
| Unauthenticated route behavior   | Redirect `/moderation` to `/`                            | Reuses the existing root-to-deck-to-login flow                                               |
| Signed-in non-moderator behavior | Existing Not Found screen                                | Matches `/gibberish` and does not reveal the moderation surface                              |
| Server authorization             | Every read RPC checks the allowlist                      | UI routing is not a security boundary                                                        |
| Surface layout                   | Standalone page outside `AppLayout`, no navigation links | Keeps internal tooling separate from the mobile app                                          |
| Reporter visibility              | Reporter handles visible; emails and user IDs excluded   | Supports triage and repeat-report recognition without unrelated account data                 |
| Message context                  | Up to five messages before and five after                | Supplies conversational context without exposing or building full thread history             |
| Context timing                   | Current rows at read time, not report-time snapshots     | Avoids snapshot storage and backfill; messages remain immutable in the current model         |
| Studio handoff                   | Copyable cycle, target, and applicable thread IDs        | Makes read-only triage actionable through the existing Studio workflow                       |
| Empty cycles                     | Omit cycles with zero remaining reports                  | Reporter deletion can leave empty cycles that no longer represent reports needing attention  |
| Pagination                       | Oldest-open first, 20 per page, keyset cursor            | Stable bounded reads with a simple triage order                                              |
| Refetching                       | Manual Refresh, no realtime                              | Avoids a new realtime authorization and update surface                                       |
| Moderation copy                  | English-only with scoped hardcoded-copy-test exclusion   | Avoids unrelated localization and Transifex work                                             |
| Storage changes                  | Allowlist plus read-only RPC support only                | No report, target, audit, or activity schema redesign                                        |

## Integration Points

- **Report storage**: Read the existing `report_cycles` and `reports` model introduced in
  `0010_reports.sql`. Preserve its open-cycle, reporter-uniqueness, and deletion-cascade semantics.

- **Database migration**: Add an additive migration after `0011_post_nsfw.sql` for the private
  allowlist, read RPC, and supporting indexes. Follow the existing `SECURITY DEFINER`, pinned
  `search_path`, `auth.uid()`, and explicit function/table privilege patterns.

- **Target and profile data**: Read existing posts, messages, threads, linked-post data, and
  profile handles through the server-authorized RPC. Do not grant clients direct access to report
  or allowlist tables.

- **API client**: Extend the existing typed Supabase RPC wrapper and shared page types rather than
  introducing a second network client.

- **Routing**: Add the standalone route without bypassing existing session/profile guards. Reuse
  the existing Not Found component for signed-in non-moderators and implement the unauthenticated
  redirect to `/` explicitly.

- **Production hosting**: Add `/moderation` to `app/public/_redirects`; retain the explicit-route
  strategy rather than adding a catch-all rewrite.

- **Localization tests**: Exclude only the moderation implementation area from the hardcoded-copy
  scan. Do not weaken scanning for the rest of the app.

- **Documentation**: Document manual moderator grant/revoke bootstrap in README.

- **Tests**: Add pgTAP coverage for authorization, payload privacy, cycle eligibility, ordering,
  pagination, and context windows; Vitest coverage for client behavior; Playwright coverage for
  route, access, loading, and read-only inbox behavior.

## Data & Schema

- **Moderator allowlist**: One private table keyed by user ID, referencing the existing auth user
  and disappearing if that auth user is deleted. Creation metadata may be stored for operations,
  but there are no roles, permissions, or UI management.

- **Privileges**: Enable RLS on the allowlist, define no client policies, and revoke table access
  from `public`, `anon`, and `authenticated`. Moderator insertion/removal occurs only through
  trusted SQL.

- **Read RPC**: A moderator-authorized `SECURITY DEFINER` RPC returns one bounded page and its
  nested report/target/context data. It is executable only by `authenticated`, rejects callers
  absent from the allowlist, and never accepts a requested moderator identity.

- **Read set**: Include open cycles with at least one report, all reports belonging to the returned
  cycles, required target/profile fields, and at most eleven messages for each reported-message
  target (the target plus up to five on either side).

- **Indexes**: Support oldest-open keyset pagination and existing cycle/report joins without adding
  client-facing table grants.

- **No domain mutations**: Do not alter existing report rows, target rows, thread rows, reporting
  RPCs, normal RLS policies, or deletion cascades.

- **No historical model**: Closed cycles, deleted targets, deleted reporters' reports, and empty
  cycles are not reconstructed or retained separately for this feature.

## Non-Functional Requirements

- **Performance**: Bound cycle pages to 20 and each message context to eleven rows. Use stable
  keyset pagination and indexes appropriate for the open-cycle ordering and joins. Reports for
  returned cycles are fetched together; separate report pagination is unnecessary at expected
  private-beta volume.

- **Security**: Every request checks current allowlist membership. Private tables remain
  inaccessible directly. RPC results contain no exact coordinates, reporter emails, reporter user
  IDs, service secrets, or unrelated profile/account fields.

- **Privacy**: Surrounding messages are available only through the moderator-authorized RPC and
  only within the selected window. Reporter handles and message context are never added to normal
  app RPC responses.

- **Integrity**: The feature performs no domain writes. Existing report submission and cycle
  behavior remain untouched.

- **Observability**: Existing client/server error logging is sufficient. Add no analytics,
  moderation action audit, or read-event tracking.

- **Accessibility**: Pagination, refresh, expandable details, and copyable identifiers are keyboard
  operable with visible focus, semantic labels, and non-color-only identification of the reported
  message.

- **Backwards compatibility**: Existing report submission and all normal app routes, RLS policies,
  tables, and localization catalogs retain their current behavior. Migration is additive.

## Error Handling

- **Unauthenticated route access**: Redirect to `/`; existing routing then reaches `/login` through
  `/deck`. Do not preserve `/moderation` as a post-login destination.

- **Signed-in non-moderator**: Render the same Not Found component used for unknown routes. Direct
  RPC access still returns access denied and no rows.

- **Revoked moderator**: The next RPC request fails with access denied; the UI switches to Not
  Found on that denied response.

- **Transient list/refresh failure**: Show a retryable internal error and preserve already-loaded
  data. A failed first load shows an error state rather than an incorrect empty inbox.

- **Empty inbox**: Distinguish successfully finding no eligible reports from loading or failure.

- **Concurrent deletion**: Omit targets/reports removed by existing cascades on the next read. No
  error or placeholder history is required.

- **Rollback**: Remove allowlist rows to stop data access immediately. Remove the route and
  production redirect in a normal redeploy; the otherwise-unused additive database objects may
  remain.

## Phasing

- **MVP**: The complete read-only slice described here: private allowlist, one paginated
  open-report RPC, standalone `/moderation` inbox, post/message details, reporter handles, bounded
  message context, manual refresh, copyable Studio identifiers, route/host integration,
  documentation, and tests.

- **Deferred**: Any mutation or additional moderation surface, including dismissal/resolution,
  content or account enforcement, email, audit/activity logs, full chat history, search/filtering,
  realtime, and additional console sections. Each requires separate design rather than implicit
  expansion of this slice.

## Success Criteria

- [ ] An allowlisted moderator can directly load and refresh `/moderation` in the production SPA
      and paginate through every open, non-empty post/message report cycle, oldest first, 20 per
      page.

- [ ] Post details include the specified target and author fields; message details include the
      linked post excerpt and up to five messages on either side with sender handles/timestamps,
      with the reported message clearly identified.

- [ ] Every listed report includes reporter handle, reason, details, and timestamp. Cycle, target,
      and applicable thread IDs are copyable for Studio follow-up.

- [ ] Closed cycles, zero-report cycles, deleted targets, and deleted reporters' reports do not
      appear.

- [ ] Signed-in non-moderators receive the same Not Found experience as `/gibberish`;
      unauthenticated `/moderation` visits redirect to `/` and then follow the existing login flow.

- [ ] Direct RPC calls by non-moderators and revoked moderators return no moderation data. Clients
      have no direct report, cycle, or allowlist table access.

- [ ] Moderation payloads contain no exact coordinates, reporter email addresses, reporter user
      IDs, or messages outside the permitted context window.

- [ ] The screen is outside `AppLayout`, has no normal navigation links, uses English-only internal
      copy outside Transifex, and leaves existing localized screens unchanged.

- [ ] Manual refresh retrieves current data; empty, loading, transient-error, access-denied, and
      concurrent-deletion states behave as specified without domain mutations.

- [ ] `make fmt-sql`, `make check`, `make db-seed && make db-test`, `make e2e`, and `make build`
      pass.

## Open Questions

None.
