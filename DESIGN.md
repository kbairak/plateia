# Design: Moderation Console for Reported Posts

## Problem Statement

Reported posts accumulate in the database, and the only way to review or act on them is manually
through Supabase Studio/SQL. Posts auto-hide after three distinct reports, but there is no way to
review the reports, restore a wrongly hidden post, or remove a post proactively. Moderators need a
dedicated, access-controlled console for finding posts in any state and applying a clear moderation
verdict.

## Goals

- Give moderators a server-paginated browser for **all posts**, including auto-hidden,
  moderator-removed, closed, and expired posts.

- Support combining moderation-state, lifecycle, report-presence, search, and sort filters, with a
  **Needs review** preset as the default.

- Let moderators **Keep**, **Remove**, or **Restore** a post according to its state, with
  server-side authorization and state validation.

- Make moderator removal a reversible soft take-down, distinct from report-driven auto-hide and
  post expiry.

- Preserve audit accountability and author visibility without exposing reporter identities or post
  coordinates.

- Keep report auto-hide behavior working across repeated review cycles.

## Out of Scope

- Chat moderation, user/account moderation, account suspension, or banning.

- Moderator management UI; moderators are granted and revoked manually in SQL.

- Editing post content, changing expiry, force-closing posts, extending TTL, or hard-deleting
  posts.

- Appeals, author notifications by email/push, or an explanation workflow.

- Bulk actions.

- Free-text moderator notes.

- An audit-log UI; audit events are recorded and inspectable in the database only.

- A desktop version of the rest of the app. Only the moderation surface is designed desktop-first.

## Proposed Solution

`/moderation` is a hidden, authenticated route outside the normal mobile app shell. It has no
navigation link in the main app. A private moderator allowlist controls access: signed-in
non-moderators see the existing 404 page, and the client learns access only through a moderation
RPC. Every moderation read and write also checks the allowlist on the server, so a hand-typed URL
or direct API call never grants access. The first moderator is added manually in SQL.

The page is a desktop-first all-posts browser with a filter bar and a list/table plus post-detail
area. It opens on the **Needs review** preset: posts with open reports, auto-hidden posts first,
then oldest open report. Clearing the preset exposes all posts. Filters are independent:

- Moderation state: Any, Visible, Auto-hidden, Removed.

- Lifecycle: Any, Open, Closed, Expired.

- Open reports only.

- Search by post text, author handle, or post ID.

- Sort by newest, oldest, or most reported.

The default preset uses report urgency rather than the general sort options. Smaller screens can
stack the list and detail, but desktop is the primary target. The detail view shows post content,
author handle, lifecycle and moderation state, report reasons/counts, timestamps, and area label.
It never shows exact coordinates, reporter identities, emails, or account-moderation data.

Each post offers only the actions valid for its current state:

- **Remove** is available for any non-removed post, whether reported or not. It soft-removes the
  post, freezes its interactions, and closes its current report cycle. The post moves to Removed
  state and remains restorable.

- **Keep** is available only when the post has open reports. It resolves the current report cycle
  and restores the post if that cycle auto-hid it.

- **Restore** is available only for moderator-removed posts that have not expired. It returns the
  post to public visibility. An expired removed post cannot be restored.

All actions require confirmation describing the effect. There are no optimistic updates: after an
action the console refreshes the affected post and list. A stale action is rejected and the console
refreshes.

Removed posts disappear from deck, discovery, and new interest/chat actions. Existing conversations
remain readable but become read-only, so no new messages can be sent through a removed post. The
author still sees the post under My posts, labelled “Removed by moderation.” Auto-hidden posts do
not get this label, and conversations tied to report auto-hides are not frozen.

Keeping or restoring a post starts a fresh report cycle. Resolved reports no longer count toward
auto-hide. Three new distinct reports can auto-hide the post again and put it back in Needs review.
Report uniqueness remains one report per user per post for the life of the post: a user who has
reported a post before cannot report it again in a later cycle. Restoring does not reopen old
reports; only new reports start a new cycle.

Every Keep, Remove, and Restore records an immutable audit event with the acting moderator, post,
action, time, and report cycle where relevant. The moderation change and audit event succeed or
fail together.

## Key Design Decisions

| Decision                  | Choice                                                                           | Rationale                                                                                      |
| ------------------------- | -------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------- |
| Access model              | Hidden `/moderation`, 404 for signed-in non-moderators, server checks everywhere | Hiding the route is not security; backend authorization must stand alone.                      |
| Moderator storage         | Private allowlist table, not a profile flag                                      | Role is never exposed through profile reads, and revocation is one row.                        |
| Surface                   | All-posts browser with filters and a Needs review preset                         | Supports both queue triage and proactive moderation from one place.                            |
| Verdict model             | Keep / Remove per report cycle                                                   | Matches existing post-level auto-hide and avoids ambiguous partial states.                     |
| Remove semantics          | Reversible soft take-down, distinct from report auto-hide                        | Preserves evidence and permits correcting mistakes without hard deletion.                      |
| Restore boundary          | Only moderator-removed, unexpired posts; Keep handles auto-hides                 | Keeps the two recovery paths unambiguous.                                                      |
| Repeated reports          | Fresh cycles; old reports stop counting; one report per user per post ever       | Prevents old reports from re-hiding posts while limiting repeated reporting by the same users. |
| Author experience         | Visible in My posts with a removed label; no notification or appeal              | Avoids silent disappearance without expanding scope.                                           |
| Removed post interactions | Public discovery and new chats blocked; existing threads readable and read-only  | Stops further contact while preserving conversation history.                                   |
| Actions                   | Single-post Remove, Keep, Restore only                                           | Enough flexibility without bulk-action accident risk or lifecycle editing.                     |
| Privacy                   | No coordinates, reporter identities, emails, or account data                     | Preserves existing privacy invariants.                                                         |
| Audit                     | Immutable action events, DB-only visibility                                      | Accountability without building a history UI yet.                                              |

## Integration Points

- App routing and auth guard: a new standalone protected route outside the normal app layout;
  non-moderator fallback reuses the existing 404 experience.

- Post-reading surfaces: deck, discovery, post detail, Interested, My posts, and chat thread
  behavior must distinguish moderator removal from report auto-hide and expiry.

- Chat sending: removed-post threads reject new messages while remaining readable.

- Reporting and auto-hide: report cycles and auto-hide counting feed the existing report flow;
  three distinct reports still auto-hide.

- Data access: all moderation reads/actions and role checks go through authenticated server RPCs,
  following the existing security-definer pattern. Clients never read moderation tables directly.

- Database tests: RLS/authorization, action state transitions, report-cycle counting, audit
  atomicity, and privacy fields.

- App tests: route guard, filter/preset behavior, action availability, confirmation, conflicts, and
  author removed label.

## Data & Schema

- **Moderator allowlist**: private server-only records mapping authenticated users to moderator
  access. No direct client access. Seeded manually.

- **Moderation removal**: a post-level removed state with actor and timestamp, separate from report
  auto-hide and lifecycle status. Lifecycle (`open`/`closed`/`expired`) remains independent.

- **Report cycles and resolutions**: reports belong to a cycle for the post. A cycle is resolved by
  Keep or Remove. Auto-hide counts open reports in the current cycle. Uniqueness stays one report
  per reporter per post across all cycles.

- **Audit events**: append-only records for Keep, Remove, and Restore, including actor, post,
  action, timestamp, and relevant cycle. Records survive later post state changes.

- **Migrations**: additive. Existing posts and reports are treated as belonging to their current
  cycle; existing auto-hidden posts remain hidden and reviewable. Existing visible posts are
  unaffected.

No hard deletes or destructive data changes are introduced.

## Non-Functional Requirements

- **Performance**: all-posts browsing, filters, search, and sorting are server-paginated; the page
  never loads the whole table.

- **Security**: moderator access is checked server-side on every moderation operation. Signed-in
  non-moderators receive the 404 experience. Revoked access stops working on the next request.

- **Privacy**: moderation payloads never include exact coordinates, reporter identity, email, or
  non-moderation account data.

- **Integrity**: moderation state change and audit event are atomic. Concurrent moderator actions
  validate current state server-side; the first valid action wins and stale actions are rejected.

- **Accessibility**: filters, list, detail, and confirmation flows are keyboard operable; actions
  remain distinguishable without relying only on color.

- **Observability**: audit events are the source of accountability; no additional analytics or
  metrics are required.

- **Backwards compatibility**: existing visibility and auto-hide behavior is unchanged for posts
  that are not moderator-removed. Existing report uniqueness is preserved.

## Error Handling

- Permission failure or revoked access returns the same 404/denied experience; no moderation data
  is revealed.

- Invalid state transitions (for example, Restore on an expired or non-removed post) are rejected
  with a clear reason and the detail refreshes.

- Concurrent decisions surface a stale-state message rather than overwriting another moderator’s
  verdict.

- Network or server failure leaves persisted state unchanged and displays an error without
  optimistic UI removal.

- Failed audit insertion fails the action; no state change without an audit record.

- Rollback plan: clear the allowlist to disable access immediately. Because removal is soft, any
  taken-down posts can be restored before rolling back the application code; migrations are
  additive.

## Phasing

- **MVP**: hidden `/moderation`; moderator allowlist and RPC authorization; all-posts paginated
  browser with filters, search, sort, and Needs review preset; details; Keep/Remove/Restore with
  confirmations; report cycles and auto-hide integration; removed-post visibility, author label,
  and read-only threads; audit events; DB and app tests.

- **Deferred**: bulk actions, moderator notes, audit UI, moderator management UI, author
  notifications, appeals, account/chat moderation, moderation analytics, and richer filtering.

## Success Criteria

- [ ] A signed-in moderator can open `/moderation`, see the Needs review preset, and switch to all
      posts including removed, closed, and expired posts.

- [ ] Filters combine correctly: moderation state, lifecycle, open reports, search, and sort;
      results are server-paginated.

- [ ] A signed-in non-moderator sees 404, and direct moderation RPC access is denied regardless of
      client UI.

- [ ] Remove hides a post from public discovery and new chats, freezes existing threads read-only,
      labels it for the author in My posts, and records an audit event.

- [ ] Restore makes a moderator-removed, unexpired post publicly visible again; expired posts
      cannot be restored.

- [ ] Keep resolves open reports and restores a report auto-hidden post. Three new distinct reports
      from users who never reported it can auto-hide it again.

- [ ] A previously resolved report never counts toward a later auto-hide, and the same user cannot
      report the same post again.

- [ ] Moderation reads never return exact coordinates, reporter identities, emails, or unrelated
      account data.

- [ ] Action and audit record are created atomically; concurrent stale actions are rejected without
      corrupting state.

## Open Questions

None.
