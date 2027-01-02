import { useCallback, useEffect, useRef, useState } from 'react';
import { useTranslation } from 'react-i18next';
import { Link, useNavigate, useParams } from 'react-router-dom';
import { api } from '../lib/api';
import { supabase } from '../lib/supabase/client';
import type { Message, ThreadDetail } from '../lib/types';
import { chatsUserPath } from '../lib/domain/chats';
import { useAuth } from '../app/AuthProvider';
import { Banner, Button, Sheet, Splash } from '../components/ui';
import { GroupSheet } from '../components/GroupSheet';
import { ReportSheet, type ReportTarget } from '../components/ReportSheet';

export default function ChatThread() {
  const { t } = useTranslation();
  const { threadId } = useParams<{ threadId: string }>();
  const { user } = useAuth();
  const navigate = useNavigate();

  const [detail, setDetail] = useState<ThreadDetail | null>(null);
  const [messages, setMessages] = useState<Message[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [text, setText] = useState('');
  const [sending, setSending] = useState(false);
  const [manageOpen, setManageOpen] = useState(false);
  const [leaveOpen, setLeaveOpen] = useState(false);
  const [leaveBusy, setLeaveBusy] = useState(false);
  const [leaveError, setLeaveError] = useState<string | null>(null);
  const [closeOpen, setCloseOpen] = useState(false);
  const [closeBusy, setCloseBusy] = useState(false);
  const [closeError, setCloseError] = useState<string | null>(null);
  const [rejoinBusy, setRejoinBusy] = useState(false);
  const [addingToGroup, setAddingToGroup] = useState(false);
  const [blockOpen, setBlockOpen] = useState(false);
  const [blockBusy, setBlockBusy] = useState(false);
  const [blockError, setBlockError] = useState<string | null>(null);
  const [reportTarget, setReportTarget] = useState<ReportTarget | null>(null);
  const [notice, setNotice] = useState<string | null>(null);
  const bottomRef = useRef<HTMLDivElement | null>(null);

  const load = useCallback(async () => {
    if (!threadId) return;
    setLoading(true);
    try {
      setDetail(await api.getThread(threadId));
      setMessages(await api.getMessages(threadId));
      setError(null);
      // Opening a thread reads it: clears this row's unread highlight and badge.
      await api.markThreadRead(threadId).catch(() => {});
    } catch {
      setError(t('chatThread.errorOpen'));
    } finally {
      setLoading(false);
    }
  }, [threadId, t]);

  useEffect(() => {
    void load();
  }, [load]);

  useEffect(() => {
    if (!threadId) return;
    const channel = supabase
      .channel(`messages:${threadId}`)
      .on(
        'postgres_changes',
        { event: 'INSERT', schema: 'public', table: 'messages', filter: `thread_id=eq.${threadId}` },
        (payload) => {
          const row = { ...(payload.new as Omit<Message, 'moderation_hidden'>), moderation_hidden: false };
          setMessages((prev) => (prev.some((m) => m.id === row.id) ? prev : [...prev, row]));
          // The other person's handle is revealed the moment they reply (get_thread
          // returns it only after they have sent a message), so refetch the detail.
          if (row.sender_id !== user?.id) {
            void api.getThread(threadId).then((d) => {
              if (d) setDetail(d);
            });
            // They're looking at the thread, so the new message is already read.
            void api.markThreadRead(threadId).catch(() => {});
          }
        },
      )
      .subscribe();
    return () => {
      void supabase.removeChannel(channel);
    };
  }, [threadId, user?.id]);

  useEffect(() => {
    bottomRef.current?.scrollIntoView({ block: 'end' });
  }, [messages.length]);

  async function send() {
    const body = text.trim();
    if (
      !body ||
      !threadId ||
      !user ||
      detail?.composer_blocked ||
      detail?.chat_closed ||
      detail?.my_status === 'left'
    ) {
      return;
    }
    setSending(true);
    try {
      const row = await api.sendMessage(threadId, user.id, body);
      setMessages((prev) => (prev.some((m) => m.id === row.id) ? prev : [...prev, row]));
      setText('');
      setError(null);
    } catch {
      setError(t('chatThread.errorSend'));
      try {
        setDetail(await api.getThread(threadId));
        setMessages(await api.getMessages(threadId));
      } catch {
        // Keep the current view; next navigation will retry.
      }
    } finally {
      setSending(false);
    }
  }

  async function leaveGroup() {
    if (!threadId) return;
    setLeaveBusy(true);
    setLeaveError(null);
    try {
      await api.leaveGroup(threadId);
      setLeaveOpen(false);
      setText('');
      await load();
    } catch {
      setLeaveError(t('chatThread.leaveError'));
    } finally {
      setLeaveBusy(false);
    }
  }

  async function rejoinGroup() {
    if (!threadId) return;
    setRejoinBusy(true);
    setError(null);
    try {
      await api.rejoinGroup(threadId);
      await load();
    } catch {
      setError(t('chatThread.rejoinBlockedError'));
    } finally {
      setRejoinBusy(false);
    }
  }

  async function closeChat() {
    if (!threadId) return;
    setCloseBusy(true);
    setCloseError(null);
    try {
      await api.closeThread(threadId);
      setCloseOpen(false);
      await load();
    } catch {
      setCloseError(t('chatThread.closeError'));
    } finally {
      setCloseBusy(false);
    }
  }

  async function reopenChat() {
    if (!threadId) return;
    setError(null);
    try {
      await api.reopenThread(threadId);
      await load();
    } catch {
      setError(t('chatThread.reopenError'));
    }
  }

  async function blockDirect() {
    if (!threadId || !detail?.other_user_id) return;
    setBlockBusy(true);
    setBlockError(null);
    try {
      await api.blockUser(detail.other_user_id);
      setBlockOpen(false);
      await load();
    } catch {
      setBlockError(t('chatThread.blockError'));
    } finally {
      setBlockBusy(false);
    }
  }

  async function addToGroup() {
    if (!threadId) return;
    setAddingToGroup(true);
    setError(null);
    try {
      const groupThreadId = await api.addPeerToPostGroup(threadId);
      navigate(`/chats/${groupThreadId}`);
    } catch {
      setError(t('chatThread.addToGroupError'));
    } finally {
      setAddingToGroup(false);
    }
  }

  if (loading) return <Splash label={t('chatThread.loading')} />;
  if (!detail) return <div className="p-4"><Banner kind="error">{error ?? t('chatThread.notFound')}</Banner></div>;

  const isLeft = detail.my_status === 'left';
  const composerDisabled = sending || detail.composer_blocked || detail.chat_closed;
  const composerPlaceholder = detail.composer_blocked
    ? detail.incoming_blocker_handle && !detail.outgoing_block_active
      ? t('chatThread.blockedBy', { handle: detail.incoming_blocker_handle })
      : detail.incoming_blocker_handle
        ? t('chatThread.placeholder')
        : t('chatThread.blockedGeneric')
    : detail.chat_closed
      ? detail.kind === 'direct'
        ? detail.you_closed && detail.other_closed
          ? t('chatThread.bothClosedComposer')
          : detail.you_closed
            ? t('chatThread.youClosedComposer')
            : t('chatThread.closedComposer')
        : t('chatThread.closedComposer')
      : t('chatThread.placeholder');

  return (
    <div className="flex h-full flex-col">
      <div className="border-b border-slate-200 bg-white px-4 py-2">
        <div className="flex items-start justify-between gap-2">
          <div className="min-w-0 flex-1">
            <button type="button" className="text-sm font-semibold text-teal-700" onClick={() => navigate('/chats')}>
              {t('chatThread.back')}
            </button>
            <div className="mt-1 font-bold">
              {detail.kind === 'group' ? (
                <>
                  {t('chatThread.group')} · {t('chats.groupMembers', { count: detail.member_count })}
                </>
              ) : detail.other_handle && detail.other_user_id ? (
                <Link
                  to={chatsUserPath(detail.other_user_id, detail.other_handle)}
                  className="text-teal-700 hover:underline"
                >
                  {detail.outgoing_block_active
                    ? t('chats.blockedHandle', { handle: detail.other_handle })
                    : `@${detail.other_handle}`}
                </Link>
              ) : detail.other_handle ? (
                <>
                  {detail.outgoing_block_active
                    ? t('chats.blockedHandle', { handle: detail.other_handle })
                    : `@${detail.other_handle}`}
                </>
              ) : (
                <span className="font-normal text-slate-400">{t('chatThread.anonymous')}</span>
              )}
            </div>
            {detail.kind === 'group' && detail.members.length > 0 && (
              <div className="truncate text-[11px] text-slate-500">
                {detail.members.map((member, index) => (
                  <span key={member.user_id}>
                    {index > 0 && ' · '}
                    {member.user_id !== user?.id ? (
                      <Link
                        to={chatsUserPath(member.user_id, member.handle)}
                        className="hover:text-teal-700 hover:underline"
                      >
                        {member.blocked
                          ? t('chats.blockedHandle', { handle: member.handle })
                          : `@${member.handle}`}
                      </Link>
                    ) : (
                      <span>@{member.handle}</span>
                    )}
                  </span>
                ))}
              </div>
            )}
            <div className="truncate text-[12px] text-slate-500">
              {detail.post_unavailable ? t('chatThread.postUnavailable') : detail.post_excerpt}
            </div>
          </div>
          {detail.kind === 'direct' && (
            <div className="flex shrink-0 items-center gap-1">
              {detail.can_add_to_group && (
                <Button
                  size="sm"
                  variant="ghost"
                  className="shrink-0"
                  disabled={addingToGroup}
                  onClick={() => void addToGroup()}
                >
                  {addingToGroup ? t('chatThread.addingToGroup') : t('chatThread.addToGroup')}
                </Button>
              )}
              {detail.other_user_id && detail.other_handle && !detail.outgoing_block_active && (
                <Button
                  size="sm"
                  variant="ghost"
                  className="shrink-0"
                  onClick={() => {
                    setBlockError(null);
                    setBlockOpen(true);
                  }}
                >
                  {t('chatThread.blockUser', { handle: detail.other_handle })}
                </Button>
              )}
              {detail.you_closed ? (
                <Button size="sm" variant="ghost" className="shrink-0" onClick={() => void reopenChat()}>
                  {t('chatThread.reopenChat')}
                </Button>
              ) : (
                <Button
                  size="sm"
                  variant="ghost"
                  className="shrink-0"
                  onClick={() => {
                    setCloseError(null);
                    setCloseOpen(true);
                  }}
                >
                  {t('chatThread.closeChat')}
                </Button>
              )}
            </div>
          )}
          {detail.kind === 'group' && detail.is_owner && detail.my_status === 'active' && (
            <div className="flex shrink-0 items-center gap-1">
              {detail.chat_closed ? (
                <Button size="sm" variant="ghost" className="shrink-0" onClick={() => void reopenChat()}>
                  {t('chatThread.reopenChat')}
                </Button>
              ) : (
                <Button
                  size="sm"
                  variant="ghost"
                  className="shrink-0"
                  onClick={() => {
                    setCloseError(null);
                    setCloseOpen(true);
                  }}
                >
                  {t('chatThread.closeChat')}
                </Button>
              )}
              {detail.post_id && (
                <Button size="sm" variant="ghost" className="shrink-0" onClick={() => setManageOpen(true)}>
                  {t('chatThread.manageGroup')}
                </Button>
              )}
            </div>
          )}
          {detail.kind === 'group' && !detail.is_owner && detail.my_status === 'active' && (
            <Button
              size="sm"
              variant="ghost"
              className="shrink-0"
              onClick={() => {
                setLeaveError(null);
                setLeaveOpen(true);
              }}
            >
              {t('chatThread.leaveGroup')}
            </Button>
          )}
        </div>
      </div>

      <div className="flex-1 space-y-2.5 overflow-auto p-4">
        {messages.length === 0 && (
          <p className="mt-6 text-center text-[13px] text-slate-400">
            {detail.kind === 'group' ? t('chatThread.emptyGroup') : t('chatThread.empty')}
          </p>
        )}
        {messages.map((message) => {
          const mine = message.sender_id === user?.id;
          const senderMember =
            detail.kind === 'group' && !mine
              ? detail.members.find((member) => member.user_id === message.sender_id)
              : undefined;
          const historicalHandle =
            detail.kind === 'group' && !mine && !senderMember
              ? detail.participant_handles[message.sender_id]
              : undefined;
          const senderHandle =
            detail.kind === 'group' && !mine
              ? senderMember?.handle ?? historicalHandle ?? t('chats.anonymous')
              : null;
          return (
            <div
              key={message.id}
              className={`flex max-w-[85%] flex-col ${mine ? 'ml-auto items-end' : 'items-start'}`}
            >
              {senderHandle && (
                <div className="mb-0.5 px-1 text-[11px] font-bold text-slate-500">
                  {senderMember ? (
                    <Link
                      to={chatsUserPath(senderMember.user_id, senderMember.handle)}
                      className="hover:text-teal-700 hover:underline"
                    >
                      {senderMember.blocked
                        ? t('chats.blockedHandle', { handle: senderHandle })
                        : `@${senderHandle}`}
                    </Link>
                  ) : historicalHandle ? (
                    <Link
                      to={chatsUserPath(message.sender_id, historicalHandle)}
                      className="hover:text-teal-700 hover:underline"
                    >
                      @{historicalHandle}
                    </Link>
                  ) : (
                    <>@{senderHandle}</>
                  )}
                </div>
              )}
              <div className="flex min-w-0 items-end gap-1.5">
                <div
                  className={`min-w-0 break-words rounded-2xl border px-3 py-2 text-[15px] ${
                    message.moderation_hidden
                      ? 'border-slate-200 bg-slate-100 italic text-slate-500'
                      : mine
                        ? 'border-teal-700 bg-teal-700 text-white'
                        : 'border-slate-200 bg-white'
                  }`}
                >
                  {message.moderation_hidden ? t('chatThread.messageRemoved') : message.body}
                </div>
                {!mine && !message.moderation_hidden && (
                  <button
                    type="button"
                    aria-label={t('report.action')}
                    title={t('report.action')}
                    className="flex h-9 w-9 shrink-0 items-center justify-center rounded-full border border-slate-200 bg-white text-lg leading-none text-slate-400 shadow-sm transition hover:text-teal-700 active:scale-95"
                    onClick={() => setReportTarget({ kind: 'message', messageId: message.id })}
                  >
                    <span aria-hidden="true">⋯</span>
                  </button>
                )}
              </div>
            </div>
          );
        })}
        <div ref={bottomRef} />
      </div>

      {error && <div className="px-4 pb-2"><Banner kind="error" onClose={() => setError(null)}>{error}</Banner></div>}
      {notice && <div className="px-4 pb-2"><Banner kind="info" onClose={() => setNotice(null)}>{notice}</Banner></div>}

      {isLeft ? (
        <div className="flex items-center gap-2 border-t border-slate-200 bg-white p-3 pb-[max(0.75rem,env(safe-area-inset-bottom))]">
          <p className="flex-1 text-sm text-slate-500">{t('chatThread.leftThisGroup')}</p>
          <Button size="sm" disabled={rejoinBusy} onClick={() => void rejoinGroup()}>
            {rejoinBusy ? t('common.loading') : t('chatThread.rejoin')}
          </Button>
        </div>
      ) : (
        <div className="flex gap-2 border-t border-slate-200 bg-white p-3 pb-[max(0.75rem,env(safe-area-inset-bottom))]">
          <input
            value={text}
            onChange={(e) => setText(e.target.value)}
            onKeyDown={(e) => {
              if (e.key === 'Enter') void send();
            }}
            disabled={composerDisabled}
            placeholder={composerPlaceholder}
            className="flex-1 rounded-xl border border-slate-200 px-3 py-2.5 text-[15px] outline-none focus:border-teal-600 disabled:bg-slate-100"
          />
          <Button onClick={() => void send()} disabled={composerDisabled}>
            {t('chatThread.send')}
          </Button>
        </div>
      )}

      {detail.kind === 'group' && detail.is_owner && detail.my_status === 'active' && detail.post_id && (
        <GroupSheet
          open={manageOpen}
          postId={detail.post_id}
          allowAdd={!detail.post_moderation_hidden}
          onClose={() => setManageOpen(false)}
          onSaved={() => {
            setManageOpen(false);
            void load();
          }}
        />
      )}

      <Sheet
        open={blockOpen}
        onClose={() => {
          if (blockBusy) return;
          setBlockOpen(false);
          setBlockError(null);
        }}
      >
        <h3 className="mb-1 text-base font-bold">
          {detail.other_handle ? t('chatThread.blockTitle', { handle: detail.other_handle }) : ''}
        </h3>
        <p className="mb-4 text-sm leading-relaxed text-slate-600">
          {detail.other_handle ? t('chatThread.blockBody', { handle: detail.other_handle }) : ''}
        </p>
        {blockError && (
          <div className="mb-3">
            <Banner kind="error" onClose={() => setBlockError(null)}>
              {blockError}
            </Banner>
          </div>
        )}
        <div className="flex flex-col gap-2">
          <Button variant="danger" className="w-full" disabled={blockBusy} onClick={() => void blockDirect()}>
            {detail.other_handle ? t('chatThread.blockUser', { handle: detail.other_handle }) : ''}
          </Button>
          <Button
            variant="ghost"
            className="w-full"
            disabled={blockBusy}
            onClick={() => {
              setBlockOpen(false);
              setBlockError(null);
            }}
          >
            {t('common.cancel')}
          </Button>
        </div>
      </Sheet>

      <Sheet
        open={closeOpen}
        onClose={() => {
          if (closeBusy) return;
          setCloseOpen(false);
          setCloseError(null);
        }}
      >
        <h3 className="mb-1 text-base font-bold">
          {t(detail.kind === 'group' ? 'chatThread.closeGroupTitle' : 'chatThread.closeDirectTitle')}
        </h3>
        <p className="mb-4 text-sm leading-relaxed text-slate-600">
          {t(detail.kind === 'group' ? 'chatThread.closeGroupBody' : 'chatThread.closeDirectBody')}
        </p>
        {closeError && (
          <div className="mb-3">
            <Banner kind="error" onClose={() => setCloseError(null)}>
              {closeError}
            </Banner>
          </div>
        )}
        <div className="flex flex-col gap-2">
          <Button variant="danger" className="w-full" disabled={closeBusy} onClick={() => void closeChat()}>
            {t('chatThread.closeChat')}
          </Button>
          <Button
            variant="ghost"
            className="w-full"
            disabled={closeBusy}
            onClick={() => {
              setCloseOpen(false);
              setCloseError(null);
            }}
          >
            {t('common.cancel')}
          </Button>
        </div>
      </Sheet>

      <ReportSheet
        open={reportTarget !== null}
        target={reportTarget}
        onClose={() => setReportTarget(null)}
        onReported={() => setNotice(t('report.success'))}
      />

      <Sheet
        open={leaveOpen}
        onClose={() => {
          if (leaveBusy) return;
          setLeaveOpen(false);
          setLeaveError(null);
        }}
      >
        <h3 className="mb-1 text-base font-bold">{t('chatThread.leaveTitle')}</h3>
        <p className="mb-4 text-sm leading-relaxed text-slate-600">{t('chatThread.leaveBody')}</p>
        {leaveError && (
          <div className="mb-3">
            <Banner kind="error" onClose={() => setLeaveError(null)}>
              {leaveError}
            </Banner>
          </div>
        )}
        <div className="flex flex-col gap-2">
          <Button variant="danger" className="w-full" disabled={leaveBusy} onClick={() => void leaveGroup()}>
            {t('chatThread.leaveGroup')}
          </Button>
          <Button
            variant="ghost"
            className="w-full"
            disabled={leaveBusy}
            onClick={() => {
              setLeaveOpen(false);
              setLeaveError(null);
            }}
          >
            {t('common.cancel')}
          </Button>
        </div>
      </Sheet>
    </div>
  );
}
