export type PostStatus = 'open' | 'closed' | 'expired';
export type SwipeDirection = 'interested' | 'skipped';
export type Reach = 'near' | 'remote' | 'all';
export type DeckSort = 'recent' | 'nearest';
export type DeckView = 'cards' | 'list';
export type ReportReasonCode =
  | 'spam'
  | 'harassment'
  | 'hate'
  | 'violence'
  | 'sexual_content'
  | 'other';

/** Safe deck/shortlist card — never contains coordinates. */
export interface PostCard {
  post_id: string;
  post_text: string;
  lang: string;
  nsfw: boolean;
  is_remote: boolean;
  area_label: string | null;
  distance_m: number | null;
  created_at: string;
  expires_at: string;
  interested_count: number;
}

/** Shortlist row: a deck card plus the thread the viewer already has, if any. */
export interface ShortlistCard extends PostCard {
  /** Non-null once a thread exists between the viewer and this post's author. */
  thread_id: string | null;
}

export interface Profile {
  id: string;
  handle: string;
  area_label: string | null;
  languages: string[];
  locale: string | null;
  verified: boolean;
  has_location: boolean;
}

/** Who the caller is in a thread: the post's author, or the one who responded. */
export type ThreadRole = 'author' | 'responder';
export type ThreadKind = 'direct' | 'group';

export interface ThreadMember {
  user_id: string;
  handle: string;
  role: 'owner' | 'member';
  blocked: boolean;
}

export interface ThreadSummary {
  thread_id: string;
  post_id: string | null;
  post_excerpt: string | null;
  other_handle: string | null;
  other_user_id: string | null;
  last_body: string | null;
  last_at: string | null;
  kind: ThreadKind;
  member_count: number;
  unread: boolean;
  my_role: ThreadRole;
  post_unavailable: boolean;
  other_blocked: boolean;
  my_status: 'active' | 'left';
  chat_closed: boolean;
  last_message_moderation_hidden: boolean;
}

export interface ThreadDetail {
  thread_id: string;
  post_id: string | null;
  post_excerpt: string | null;
  other_handle: string | null;
  other_user_id: string | null;
  kind: ThreadKind;
  member_count: number;
  members: ThreadMember[];
  is_owner: boolean;
  can_add_to_group: boolean;
  post_unavailable: boolean;
  post_moderation_hidden: boolean;
  composer_blocked: boolean;
  outgoing_block_active: boolean;
  incoming_blocker_handle: string | null;
  my_status: 'active' | 'left';
  chat_closed: boolean;
  you_closed: boolean;
  other_closed: boolean;
  participant_handles: Record<string, string>;
}

export interface GroupCandidate {
  group_thread_id: string | null;
  user_id: string;
  handle: string;
  in_group: boolean;
  blocked_by_me: boolean;
}

export interface Message {
  id: string;
  thread_id: string;
  sender_id: string;
  body: string | null;
  created_at: string;
  moderation_hidden: boolean;
}

export interface MyPost {
  id: string;
  text: string;
  lang: string;
  nsfw: boolean;
  is_remote: boolean;
  area_label: string | null;
  status: PostStatus;
  expires_at: string;
  created_at: string;
  interested_count: number;
  moderation_hidden: boolean;
}

export interface ActiveBlock {
  target_id: string;
  handle: string;
  started_at: string;
}

export type AccountStanding = 'active' | 'suspended' | 'banned';

export interface AccountStandingInfo {
  standing: AccountStanding;
  suspended_until: string | null;
}

export type ModerationTargetKind = 'post' | 'message';
export type ModerationResolution = 'dismissed' | 'actioned';
export type ModerationCycleStatusFilter = 'open' | 'all' | 'dismissed' | 'actioned';
export type ModerationEmailStatusFilter = 'any' | 'attention' | 'failed' | 'accepted' | 'none';
export type ModerationEmailStatus = 'queued' | 'sending' | 'accepted' | 'failed' | 'cancelled';
export type ModerationEmailKind = 'warning' | 'author_action' | 'reporter_outcome';

export interface ModerationEmail {
  id: string;
  kind: ModerationEmailKind;
  recipient_handle: string | null;
  status: ModerationEmailStatus;
  attempts: number;
  last_error: string | null;
  queued_at: string;
  last_attempt_at: string | null;
  accepted_at: string | null;
  created_at: string;
}

export interface ModerationReport {
  reporter_handle: string | null;
  reason_code: ReportReasonCode;
  details: string | null;
  created_at: string;
}

export interface ModerationPostTarget {
  id: string;
  text: string;
  author_handle: string | null;
  lang: string;
  nsfw: boolean;
  area_label: string | null;
  status: PostStatus;
  moderation_hidden: boolean;
  created_at: string;
}

export interface ModerationContextMessage {
  id: string;
  body: string;
  sender_handle: string | null;
  created_at: string;
  is_reported: boolean;
  moderation_hidden: boolean;
}

export interface ModerationMessageTarget {
  thread_id: string;
  post_excerpt: string | null;
  moderation_hidden: boolean;
  messages: ModerationContextMessage[];
}

interface ModerationReportCycleBase {
  cycle_id: string;
  target_id: string;
  target_user_id: string;
  target_standing: AccountStanding;
  target_suspended_until: string | null;
  opened_at: string;
  closed_at: string | null;
  resolution: ModerationResolution | null;
  report_count: number;
  reports: ModerationReport[];
  emails: ModerationEmail[];
}

export type ModerationReportCycle =
  | (ModerationReportCycleBase & {
      target_kind: 'post';
      post: ModerationPostTarget;
      message: null;
    })
  | (ModerationReportCycleBase & {
      target_kind: 'message';
      post: null;
      message: ModerationMessageTarget;
    });

export interface ModerationReportCycleRow {
  cycle: ModerationReportCycle;
  row_cursor: string;
}
