# Design: Reporting Posts and Messages

## Problem Statement

Users can block and leave/close chats, but there is no way to flag problematic posts or messages
for future moderation. Reporting must capture structured, trustworthy data now without building a
moderation console or taking automatic enforcement actions yet. Reports should work within existing
visibility, block, leave/close, soft-state, and privacy rules.

This design adds reporting for **posts** and **messages**, saved only in the database for later
moderation. Moderator-facing UI and verdicts are deliberately deferred.

## Goals

- A signed-in user can report a visible, non-own post from Deck or Interested cards.

- A signed-in user can report a visible, non-own message from ChatThread.

- Reports capture reporter, target, required reason category, optional details, timestamp, and
  report cycle.

- Report cycles are modeled now: one open cycle per target; duplicate reports by the same reporter
  in one cycle are idempotent; after a future cycle closes, a later report can start a new cycle.

- Reports respect blocks, leaves/closures, frozen history, NSFW marking, and content visibility.

- Stored reports reference live content only; no content snapshots. Target/reporter deletion
  cascades.

- Reporting itself causes no visible or automatic enforcement side effect.

## Out of Scope

- Moderation UI, moderation queue, report browsing, or verdict actions (Keep/Remove/Restore/etc.).

- APIs or UI to close/resolve report cycles now; schema is ready for later moderation.

- Auto-hide thresholds, automatic content removal, account suspension, or user reports.

- Notifications to reported users, reporter identities exposed to anyone, or reporter status
  badges.

- Report rate limiting/quotas across different targets, anti-brigading scoring, or trust levels.

- Evidence snapshots or retention after target/reporter account deletion.

- Editing/deleting reports, appeals, audit UI, or bulk reporting.

## Proposed Solution

### Reporter experience

- **Posts:** a subtle Report action on Deck cards and Interested cards.

- **Messages:** a subtle Report action on non-own message rows in ChatThread.

- Tapping opens one shared bottom sheet:
  - required reason category;

  - optional short details text;

  - Submit and Cancel.

- On NSFW posts, the sexual-content category is labeled **Unmarked NSFW** and is
  unavailable/rejected because the post is already marked NSFW. On messages the same category is
  labeled **Sexual content** because messages have no NSFW flag.

- Submitting shows brief success feedback. The target/reporter state does not visibly change and
  the form acts as confirmation; no extra confirmation dialog.

- Repeating a report in the same open cycle is an idempotent success without another row or reason
  change.

- Own content and hidden/blocked/removed/unavailable targets never show the action; server guards
  enforce it regardless of client UI.

### Reason categories

One shared compact set, stored as stable codes with localized UI labels:

- Spam

- Harassment or abuse

- Hate

- Violence or threats

- Unmarked NSFW (posts) / Sexual content (messages)

- Other

Details are optional short plain text for nuance. Category labels are localized; stored codes and
details are not translated and are visible only to server/moderation surfaces later.

### Report cycles

- Each target (post or message) has report cycles.

- The first report for a target with no open cycle creates an open cycle and attaches the report.

- Further reports for that target attach to the existing open cycle.

- At most one reporter may have one report per target per cycle; repeat submission within the same
  open cycle is an idempotent no-op.

- Once a cycle is closed (future moderation action), later reports create a fresh open cycle and
  the same reporter may report the target again in that new cycle.

- No cycle closes automatically and no close/resolve action ships in this phase.

- Reports belong to a cycle; the cycle owns the target reference so reports and target identity
  cannot drift apart.

### Eligibility and target guards

Server-side submission requires an authenticated reporter and checks:

- **Posts:** post exists, is open/visible to reporter, not authored by reporter, and not hidden by
  an active block in either direction. Closed/expired/unavailable posts return a generic
  unavailable error. The sexual-content category is rejected when the post is marked NSFW.

- **Messages:** reporter can read the message under current rules (active membership,
  voluntary-left frozen cutoff, block freeze), and is not the sender. Removed/non-participant
  access or hidden messages return generic unavailable.

- Reporting is allowed regardless of chat close state when the message/post is still readable;
  closed chats remain readable. Reporting a frozen left-history message is allowed because it is
  visible to that reporter.

- A report never blocks, hides, leaves, closes, or modifies the target or reporter relationship.

- Block/leave/close behavior is otherwise unchanged.

### Data model

- **Report cycles** reference either a post or a message (exactly one target, cascading with target
  deletion), with open timestamp and nullable close timestamp for future moderation. A partial
  unique constraint ensures at most one open cycle per target.

- **Reports** reference a cycle, reporter, stable reason code, optional details, and created
  timestamp. Uniqueness is one report per reporter per cycle.

- **Unified storage:** one cycle table and one report table for both post and message reports, with
  nullable target foreign keys on cycles. This preserves referential integrity/cascades and gives
  future moderation one queue; future user reports can extend with another nullable target FK.

- **References only:** no snapshots of reported post/message bodies. Target deletion cascades its
  cycles/reports; reporter deletion cascades their reports (empty open cycles are inert and may
  remain without affecting behavior).

- Reports/cycles are server-managed; clients never read or write them directly. Only authenticated
  report-submission RPCs expose writes; moderation reads come later.

- Additive migration; no existing posts/messages/threads changed. No legacy report data.

## Key Design Decisions

| Decision        | Choice                                                                  | Rationale                                                            |
| --------------- | ----------------------------------------------------------------------- | -------------------------------------------------------------------- |
| Scope           | Report posts and messages; save rows only                               | Capture trustworthy data before building moderation                  |
| Reason input    | Required category + optional short details                              | Structured triage with room for nuance                               |
| Categories      | Shared six-category set with stable codes                               | Consistent moderation filters across posts/messages                  |
| Sexual category | Shared `sexual_content` code; contextual labels                         | One bucket while forbidding “Unmarked NSFW” on marked-NSFW posts     |
| Retention       | References only; cascade on target/reporter deletion                    | Avoid duplicate content/privacy retention; single source of truth    |
| Duplicates      | One report per reporter per cycle; idempotent in same cycle             | Prevents spam while allowing future cycles                           |
| Cycles          | Modeled now; lazy open on first report; close deferred                  | Ready for future moderation without building it now                  |
| Eligibility     | Visible, non-own only; server-enforced                                  | Avoid blind/retaliatory reports; respect blocks/leave/frozen history |
| Side effects    | None; reporting only persists data                                      | Explicitly passive phase                                             |
| Storage layout  | Unified cycles + reports tables with nullable target FKs                | Preserves FKs/cascades and gives future moderation one queue         |
| Reporter UI     | Deck + Interested post cards, non-own ChatThread messages, shared sheet | Contextual reporting wherever content is encountered                 |

## Integration Points

- **Database:** add report cycle/report storage, target/reporter FKs, partial uniqueness for open
  cycles, per-cycle reporter uniqueness, server-only table privileges/RLS, and authenticated
  security-definer submission RPCs for posts and messages with visibility/NSFW guards.

- **App API/types:** report submission wrappers and reason/category constants; localized labels
  mapped to stable codes; no report read APIs in this phase.

- **Deck and Interested:** subtle Report action on post cards; pass post NSFW state to hide/disable
  Unmarked NSFW category; no change to swipe/shortlist/chat behavior.

- **ChatThread:** subtle Report action on visible non-own messages; no action on own messages,
  hidden/removed identities, or system/non-message content.

- **Shared report sheet + i18n:** category list, contextual NSFW label, optional details field,
  submit/cancel, success/error copy in all enabled locales.

- **Preserved contracts:** block/leave/close rules, read visibility, privacy (no coordinates,
  reporter identity never exposed to reported user), existing message/post tables unchanged.

## Data & Schema

- `report_cycles`: identity, nullable post target FK, nullable message target FK,
  exactly-one-target check, opened timestamp, nullable closed timestamp; cascades from target
  deletion; partial unique constraint one open cycle per post/message target.

- `reports`: identity, cycle FK cascade, reporter FK cascade, reason code check against allowed
  stable codes, optional details text, created timestamp; unique cycle + reporter.

- Report rows immutable in this phase; cycle closure/outcomes added/used by future moderation.

- No snapshots, no mutation of posts/messages, no existing-data backfill, additive migration only.

## Non-Functional Requirements

- **Performance:** target/report indexes support cycle lookup and uniqueness; submission is a
  single transactional RPC; no impact on deck/chat read paths.

- **Security:** auth required; server visibility/non-own/NSFW checks; tables inaccessible directly
  to clients; reporter identity never returned to reported users; target existence hidden via
  generic unavailable errors; no coordinates exposed.

- **Observability:** report/cycle timestamps and reason/details are the stored record; no new
  analytics required in this passive phase.

- **Backwards compatibility:** additive; existing app behavior and visibility unchanged except new
  report controls; no legacy report rows.

- **Localization/accessibility:** category labels, sheet copy, and feedback localized; report
  controls keyboard/screen-reader accessible and not color-only.

## Error Handling

- Unauthenticated or malformed requests rejected; invalid reason/details length rejected.

- Own, hidden, blocked, removed, unavailable, or NSFW-category-on-NSFW-post reports rejected with
  generic unavailable/invalid-reason errors; no target details leaked.

- Concurrent first reports for the same target converge on one open cycle via partial uniqueness
  and transactional retry/no-op logic.

- Duplicate same-reporter report in the open cycle succeeds idempotently without altering the
  original reason/details.

- Failed submissions persist nothing and show generic UI error; successful submission shows brief
  feedback and leaves target UI unchanged.

- Target/reporter deletion cascades cleanly; no dangling report rows.

- Rollback: additive schema; removing UI/RPCs leaves inert tables; no destructive cleanup required.

## Phasing

- **MVP:** unified report cycles/reports schema + guards, post/message submission RPCs, shared
  report sheet on Deck/Interested/ChatThread, categories/NSFW rule, localization, DB and e2e tests.

- **Deferred:** moderation UI/queue, cycle close/resolution actions, auto-hide/moderation
  enforcement, user reports, rate limits/anti-abuse scoring, appeals, notifications, report status
  UI, snapshot retention.

## Success Criteria

- [ ] Signed-in user can report a visible non-own post from Deck and Interested via the shared
      sheet; own/hidden/blocked/closed/expired posts are rejected server-side.

- [ ] Signed-in user can report a visible non-own message from ChatThread; own/hidden/removed
      messages are rejected; left/frozen visible history follows read rules.

- [ ] Required category + optional details are stored; categories use stable codes and localized
      labels; Unmarked NSFW is forbidden on marked-NSFW posts while Sexual content works on
      messages.

- [ ] One open cycle per target is created lazily; duplicate reporter in same cycle is idempotent
      with one row; future closed cycles allow a new cycle/report by same reporter.

- [ ] Reports/cycles use references only, cascade on target/reporter deletion, and are inaccessible
      directly to clients.

- [ ] Reporting has no visible or automatic enforcement side effect.

- [ ] DB/RLS tests, app checks, and e2e tests cover submission, guards, cycles, duplicates, and UI.

## Open Questions

None.
