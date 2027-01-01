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
  const [addingToGroup, setAddingToGroup] = useState(false);
  const [addedToGroup, setAddedToGroup] = useState(false);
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
          const row = payload.new as Message;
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
    if (!body || !threadId || !user) return;
    setSending(true);
    try {
      const row = await api.sendMessage(threadId, user.id, body);
      setMessages((prev) => (prev.some((m) => m.id === row.id) ? prev : [...prev, row]));
      setText('');
      setError(null);
    } catch {
      setError(t('chatThread.errorSend'));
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
      navigate('/chats');
    } catch {
      setLeaveError(t('chatThread.leaveError'));
      setLeaveBusy(false);
    }
  }

  async function addToGroup() {
    if (!threadId) return;
    setAddingToGroup(true);
    setError(null);
    try {
      await api.addPeerToPostGroup(threadId);
      setDetail((prev) => (prev ? { ...prev, can_add_to_group: false } : prev));
      setAddedToGroup(true);
    } catch {
      setError(t('chatThread.addToGroupError'));
    } finally {
      setAddingToGroup(false);
    }
  }

  if (loading) return <Splash label={t('chatThread.loading')} />;
  if (!detail) return <div className="p-4"><Banner kind="error">{error ?? t('chatThread.notFound')}</Banner></div>;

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
                  @{detail.other_handle}
                </Link>
              ) : detail.other_handle ? (
                <>@{detail.other_handle}</>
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
                        @{member.handle}
                      </Link>
                    ) : (
                      <span>@{member.handle}</span>
                    )}
                  </span>
                ))}
              </div>
            )}
            <div className="truncate text-[12px] text-slate-500">{detail.post_excerpt}</div>
            {addedToGroup && (
              <div className="mt-0.5 text-[11px] font-semibold text-teal-700">
                {t('chatThread.addedToGroup')}
              </div>
            )}
          </div>
          {detail.kind === 'direct' && detail.can_add_to_group && (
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
          {detail.kind === 'group' && detail.is_owner && detail.post_id && (
            <Button size="sm" variant="ghost" className="shrink-0" onClick={() => setManageOpen(true)}>
              {t('chatThread.manageGroup')}
            </Button>
          )}
          {detail.kind === 'group' && !detail.is_owner && (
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
          const senderHandle = detail.kind === 'group' && !mine
            ? senderMember?.handle ?? t('chats.anonymous')
            : null;
          return (
            <div
              key={message.id}
              className={`flex max-w-[80%] flex-col ${mine ? 'ml-auto items-end' : 'items-start'}`}
            >
              {senderHandle && (
                <div className="mb-0.5 px-1 text-[11px] font-bold text-slate-500">
                  {senderMember ? (
                    <Link
                      to={chatsUserPath(senderMember.user_id, senderMember.handle)}
                      className="hover:text-teal-700 hover:underline"
                    >
                      @{senderHandle}
                    </Link>
                  ) : (
                    <>@{senderHandle}</>
                  )}
                </div>
              )}
              <div
                className={`max-w-full break-words rounded-2xl border px-3 py-2 text-[15px] ${
                  mine ? 'border-teal-700 bg-teal-700 text-white' : 'border-slate-200 bg-white'
                }`}
              >
                {message.body}
              </div>
            </div>
          );
        })}
        <div ref={bottomRef} />
      </div>

      {error && <div className="px-4 pb-2"><Banner kind="error" onClose={() => setError(null)}>{error}</Banner></div>}

      <div className="flex gap-2 border-t border-slate-200 bg-white p-3 pb-[max(0.75rem,env(safe-area-inset-bottom))]">
        <input
          value={text}
          onChange={(e) => setText(e.target.value)}
          onKeyDown={(e) => {
            if (e.key === 'Enter') void send();
          }}
          disabled={sending}
          placeholder={t('chatThread.placeholder')}
          className="flex-1 rounded-xl border border-slate-200 px-3 py-2.5 text-[15px] outline-none focus:border-teal-600 disabled:bg-slate-100"
        />
        <Button onClick={() => void send()} disabled={sending}>
          {t('chatThread.send')}
        </Button>
      </div>

      {detail.kind === 'group' && detail.post_id && (
        <GroupSheet
          open={manageOpen}
          postId={detail.post_id}
          onClose={() => setManageOpen(false)}
          onSaved={() => {
            setManageOpen(false);
            void load();
          }}
        />
      )}

      <Sheet
        open={leaveOpen}
        onClose={() => {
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
