import { supabase } from './supabase/client';
import type {
  AccountStandingInfo,
  ActiveBlock,
  GroupCandidate,
  Message,
  ModerationCycleStatusFilter,
  ModerationEmailStatusFilter,
  ModerationReportCycle,
  ModerationReportCycleRow,
  ModerationResolution,
  MyPost,
  PostCard,
  Profile,
  ReportReasonCode,
  ShortlistCard,
  SwipeDirection,
  ThreadDetail,
  ThreadRole,
  ThreadSummary,
} from './types';

export class ApiError extends Error {
  constructor(
    public code: string,
    message?: string,
  ) {
    super(message ?? code);
    this.name = 'ApiError';
  }
}

export function isAccountRestrictedError(error: unknown): boolean {
  return (
    error instanceof ApiError &&
    (error.code === 'account_restricted' || error.message.includes('account_restricted'))
  );
}

async function rpc<T>(fn: string, args?: Record<string, unknown>): Promise<T> {
  const { data, error } = await supabase.rpc(fn, args);
  if (error) {
    const apiError = new ApiError(error.message || 'rpc_error', error.message);
    if (isAccountRestrictedError(apiError) && typeof window !== 'undefined') {
      window.dispatchEvent(new Event('plateia:account-restricted'));
    }
    throw apiError;
  }
  return data as T;
}

async function moderationRpc<T>(fn: string, args?: Record<string, unknown>): Promise<T> {
  try {
    return await rpc<T>(fn, args);
  } catch (err) {
    if (
      err instanceof ApiError &&
      (err.code === 'moderator_access_denied' || err.message.includes('moderator_access_denied'))
    ) {
      throw new ApiError('moderator_access_denied');
    }
    throw err;
  }
}

function firstRow<T>(data: T[] | T | null): T | null {
  if (Array.isArray(data)) return (data[0] as T) ?? null;
  return (data as T) ?? null;
}

function notifyInterestedChanged(): void {
  if (typeof window !== 'undefined') window.dispatchEvent(new Event('plateia:interested'));
}

/** Unread chat state or the chat list changed — refresh badges and the list. */
function notifyChatsChanged(): void {
  if (typeof window !== 'undefined') window.dispatchEvent(new Event('plateia:chats'));
}

export interface DeckParams {
  reach: string;
  sort: string;
  radiusKm: number;
  includeNsfw: boolean;
  languages: string[] | null;
  limit?: number;
  cursor?: string | null;
}

/** Default page size for paginated list RPCs. */
export const PAGE_SIZE = 20;

/** A page of rows plus the cursor to fetch the next one (null = no more). */
export interface Page<T> {
  rows: T[];
  nextCursor: string | null;
}

type WithCursor<T> = T & { row_cursor: string };

function toPage<T>(rows: Array<WithCursor<T>>, limit: number): Page<T> {
  const nextCursor = rows.length >= limit ? (rows[rows.length - 1]?.row_cursor ?? null) : null;
  return { rows, nextCursor };
}

export const api = {
  // profile ------------------------------------------------------------------
  getMyProfile: async (): Promise<Profile | null> => {
    const row = firstRow(
      await rpc<Profile[]>('get_my_profile'),
    ) as (Omit<Profile, 'languages'> & { languages: string[] | null }) | null;
    if (!row) return null;
    return { ...row, languages: row.languages ?? [] };
  },
  setMyLocale: (locale: string) => rpc<void>('set_my_locale', { p_locale: locale }),
  upsertProfile: (input: {
    handle: string;
    languages: string[];
    longitude: number | null;
    latitude: number | null;
    areaLabel: string | null;
  }) =>
    rpc<void>('upsert_my_profile', {
      p_handle: input.handle,
      p_languages: input.languages,
      p_longitude: input.longitude,
      p_latitude: input.latitude,
      p_area_label: input.areaLabel,
    }),

  // posts --------------------------------------------------------------------
  createPost: (input: {
    text: string;
    ttlSeconds: number;
    nsfw: boolean;
    lang: string;
    isRemote: boolean;
    longitude: number | null;
    latitude: number | null;
    areaLabel: string | null;
  }) =>
    rpc<string>('create_post', {
      p_text: input.text,
      p_ttl_seconds: input.ttlSeconds,
      p_nsfw: input.nsfw,
      p_lang: input.lang,
      p_is_remote: input.isRemote,
      p_longitude: input.longitude,
      p_latitude: input.latitude,
      p_area_label: input.areaLabel,
    }),
  getMyPosts: () => rpc<MyPost[]>('get_my_posts'),
  closePost: (postId: string) => rpc<void>('close_post', { p_post_id: postId }),
  setPostNsfw: (postId: string, nsfw: boolean) =>
    rpc<void>('set_post_nsfw', { p_post_id: postId, p_nsfw: nsfw }),

  // deck / swipes ------------------------------------------------------------
  getDeck: async (params: DeckParams): Promise<Page<PostCard>> => {
    const limit = params.limit ?? PAGE_SIZE;
    const rows = await rpc<Array<WithCursor<PostCard>>>('get_deck', {
      p_reach: params.reach,
      p_sort: params.sort,
      p_radius_km: params.radiusKm,
      p_include_nsfw: params.includeNsfw,
      p_languages: params.languages,
      p_limit: limit,
      p_cursor: params.cursor ?? null,
    });
    return toPage(rows, limit);
  },
  swipePost: async (postId: string, direction: SwipeDirection) => {
    await rpc<void>('swipe_post', { p_post_id: postId, p_direction: direction });
    notifyInterestedChanged();
  },
  undoSwipe: (postId: string) => rpc<void>('undo_swipe', { p_post_id: postId }),
  getInterested: async (opts?: { limit?: number; cursor?: string | null }): Promise<Page<ShortlistCard>> => {
    const limit = opts?.limit ?? PAGE_SIZE;
    const rows = await rpc<Array<WithCursor<ShortlistCard>>>('get_interested', {
      p_limit: limit,
      p_cursor: opts?.cursor ?? null,
    });
    return toPage(rows, limit);
  },
  countInterested: () => rpc<number>('count_my_interested'),
  discardInterested: async (postId: string) => {
    await rpc<void>('discard_interested', { p_post_id: postId });
    notifyInterestedChanged();
  },

  // chat ---------------------------------------------------------------------
  startChat: async (postId: string) => {
    const threadId = await rpc<string>('start_chat', { p_post_id: postId });
    notifyInterestedChanged();
    return threadId;
  },
  getMyThreads: async (opts?: {
    limit?: number;
    cursor?: string | null;
    role?: ThreadRole | null;
    postId?: string | null;
    userId?: string | null;
  }): Promise<Page<ThreadSummary>> => {
    const limit = opts?.limit ?? PAGE_SIZE;
    const rows = await rpc<Array<WithCursor<ThreadSummary>>>('get_my_threads', {
      p_limit: limit,
      p_cursor: opts?.cursor ?? null,
      p_role: opts?.role ?? null,
      p_post_id: opts?.postId ?? null,
      p_user_id: opts?.userId ?? null,
    });
    return toPage(rows, limit);
  },
  getThread: async (threadId: string): Promise<ThreadDetail | null> =>
    firstRow(await rpc<ThreadDetail[]>('get_thread', { p_thread_id: threadId })),
  markThreadRead: async (threadId: string) => {
    await rpc<void>('mark_thread_read', { p_thread_id: threadId });
    notifyChatsChanged();
  },
  countUnreadThreads: () => rpc<number>('count_unread_threads'),
  ensurePostGroup: (postId: string) =>
    rpc<string>('ensure_post_group', { p_post_id: postId }),
  addPeerToPostGroup: async (threadId: string) => {
    const groupThreadId = await rpc<string>('add_peer_to_post_group', { p_thread_id: threadId });
    notifyChatsChanged();
    return groupThreadId;
  },
  getPostGroupCandidates: (postId: string) =>
    rpc<GroupCandidate[]>('get_post_group_candidates', { p_post_id: postId }),
  syncPostGroupMembers: async (postId: string, userIds: string[]) => {
    const threadId = await rpc<string | null>('sync_post_group_members', {
      p_post_id: postId,
      p_user_ids: userIds,
    });
    notifyChatsChanged();
    return threadId;
  },
  leaveGroup: async (threadId: string) => {
    await rpc<void>('leave_group', { p_thread_id: threadId });
    notifyChatsChanged();
  },
  rejoinGroup: async (threadId: string) => {
    await rpc<void>('rejoin_group', { p_thread_id: threadId });
    notifyChatsChanged();
  },
  closeThread: async (threadId: string) => {
    await rpc<void>('close_thread', { p_thread_id: threadId });
    notifyChatsChanged();
  },
  reopenThread: async (threadId: string) => {
    await rpc<void>('reopen_thread', { p_thread_id: threadId });
    notifyChatsChanged();
  },
  getMessages: (threadId: string) =>
    rpc<Message[]>('get_thread_messages', { p_thread_id: threadId }),
  sendMessage: async (threadId: string, senderId: string, body: string) => {
    const { data, error } = await supabase
      .from('messages')
      .insert({ thread_id: threadId, sender_id: senderId, body })
      .select('id, thread_id, sender_id, body, created_at')
      .single();
    if (error) {
      try {
        const rows = await rpc<AccountStandingInfo[]>('get_my_account_standing');
        if (
          (rows[0]?.standing ?? 'active') !== 'active' &&
          typeof window !== 'undefined'
        ) {
          window.dispatchEvent(new Event('plateia:account-restricted'));
        }
      } catch {
        // Keep the original insert error as the caller-visible failure.
      }
      throw new ApiError(error.message);
    }
    return { ...data, moderation_hidden: false } as Message;
  },

  // notifications ------------------------------------------------------------
  savePushSubscription: (input: {
    endpoint: string;
    p256dh: string;
    auth: string;
    platform?: string;
  }) =>
    rpc<void>('save_push_subscription', {
      p_endpoint: input.endpoint,
      p_p256dh: input.p256dh,
      p_auth: input.auth,
      p_platform: input.platform ?? 'web',
    }),
  deletePushSubscription: (endpoint: string) =>
    rpc<void>('delete_push_subscription', { p_endpoint: endpoint }),

  // blocks -------------------------------------------------------------------
  blockUser: async (targetId: string) => {
    await rpc<void>('block_user', { p_target_id: targetId });
    notifyInterestedChanged();
    notifyChatsChanged();
  },
  unblockUser: async (targetId: string) => {
    await rpc<void>('unblock_user', { p_target_id: targetId });
    notifyInterestedChanged();
    notifyChatsChanged();
  },
  getMyBlocks: () => rpc<ActiveBlock[]>('get_my_blocks'),

  // reports ------------------------------------------------------------------
  reportPost: (postId: string, reasonCode: ReportReasonCode, details: string | null) =>
    rpc<void>('report_post', {
      p_post_id: postId,
      p_reason_code: reasonCode,
      p_details: details,
    }),
  reportMessage: (messageId: string, reasonCode: ReportReasonCode, details: string | null) =>
    rpc<void>('report_message', {
      p_message_id: messageId,
      p_reason_code: reasonCode,
      p_details: details,
    }),

  // moderation ---------------------------------------------------------------
  getModerationReportCycles: async (
    cursor: string | null = null,
    filters: {
      cycleStatus?: ModerationCycleStatusFilter;
      emailStatus?: ModerationEmailStatusFilter;
    } = {},
  ): Promise<Page<ModerationReportCycle>> => {
    const cycleStatus = filters.cycleStatus ?? 'open';
    const emailStatus = filters.emailStatus ?? 'any';
    const rows = await moderationRpc<ModerationReportCycleRow[]>('get_moderation_report_cycles', {
      p_limit: PAGE_SIZE,
      p_cursor: cursor,
      p_cycle_status: cycleStatus,
      p_email_status: emailStatus,
    });
    return {
      rows: rows.map((row) => row.cycle),
      nextCursor: rows.length >= PAGE_SIZE ? (rows[rows.length - 1]?.row_cursor ?? null) : null,
    };
  },
  getModerationReportCycle: async (cycleId: string): Promise<ModerationReportCycle | null> => {
    const rows = await moderationRpc<ModerationReportCycleRow[]>('get_moderation_report_cycles', {
      p_limit: 1,
      p_cursor: null,
      p_cycle_status: 'all',
      p_email_status: 'any',
      p_cycle_id: cycleId,
    });
    return rows[0]?.cycle ?? null;
  },
  resolveModerationReportCycle: (
    cycleId: string,
    outcome: ModerationResolution,
    emailReporters = false,
  ) =>
    moderationRpc<void>('moderator_resolve_report_cycle', {
      p_cycle_id: cycleId,
      p_outcome: outcome,
      p_email_reporters: emailReporters,
    }),
  setModerationPostHidden: (postId: string, hidden: boolean, emailAuthor = false) =>
    moderationRpc<void>('moderator_set_post_hidden', {
      p_post_id: postId,
      p_hidden: hidden,
      p_email_author: emailAuthor,
    }),
  setModerationMessageHidden: (messageId: string, hidden: boolean, emailSender = false) =>
    moderationRpc<void>('moderator_set_message_hidden', {
      p_message_id: messageId,
      p_hidden: hidden,
      p_email_sender: emailSender,
    }),
  suspendModerationUser: (userId: string, days: number, emailUser = false) =>
    moderationRpc<void>('moderator_suspend_user', {
      p_user_id: userId,
      p_days: days,
      p_email_user: emailUser,
    }),
  liftModerationSuspension: (userId: string) =>
    moderationRpc<void>('moderator_lift_suspension', { p_user_id: userId }),
  banModerationUser: (userId: string, emailUser = false) =>
    moderationRpc<void>('moderator_ban_user', {
      p_user_id: userId,
      p_email_user: emailUser,
    }),
  unbanModerationUser: (userId: string) =>
    moderationRpc<void>('moderator_unban_user', { p_user_id: userId }),
  warnModerationUser: (cycleId: string) =>
    moderationRpc<void>('moderator_warn_user', { p_cycle_id: cycleId }),
  retryModerationEmail: (emailId: string) =>
    moderationRpc<void>('moderator_retry_email', { p_email_id: emailId }),

  // account ------------------------------------------------------------------
  getMyAccountStanding: async (): Promise<AccountStandingInfo> => {
    const row = firstRow(await rpc<AccountStandingInfo[]>('get_my_account_standing'));
    return {
      standing: row?.standing ?? 'active',
      suspended_until: row?.suspended_until ?? null,
    };
  },
  deleteMyAccount: () => rpc<void>('delete_my_account'),
};
