import { useCallback, useEffect, useRef, useState } from 'react';
import { useTranslation } from 'react-i18next';
import { useNavigate, useParams } from 'react-router-dom';
import { api } from '../lib/api';
import { supabase } from '../lib/supabase/client';
import type { Message, ThreadDetail } from '../lib/types';
import { useAuth } from '../app/AuthProvider';
import { Banner, Button, Splash } from '../components/ui';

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

  if (loading) return <Splash label={t('chatThread.loading')} />;
  if (!detail) return <div className="p-4"><Banner kind="error">{error ?? t('chatThread.notFound')}</Banner></div>;

  return (
    <div className="flex h-full flex-col">
      <div className="border-b border-slate-200 bg-white px-4 py-2">
        <button type="button" className="text-sm font-semibold text-teal-700" onClick={() => navigate('/chats')}>
          {t('chatThread.back')}
        </button>
        <div className="mt-1 font-bold">
          {detail.other_handle ? (
            <>@{detail.other_handle}</>
          ) : (
            <span className="font-normal text-slate-400">{t('chatThread.anonymous')}</span>
          )}
        </div>
        <div className="truncate text-[12px] text-slate-500">{detail.post_excerpt}</div>
      </div>

      {detail.blocked && (
        <div className="p-3">
          <Banner kind="error">{t('chatThread.blockedBanner')}</Banner>
        </div>
      )}

      <div className="flex-1 space-y-2.5 overflow-auto p-4">
        {messages.length === 0 && (
          <p className="mt-6 text-center text-[13px] text-slate-400">
            {t('chatThread.empty')}
          </p>
        )}
        {messages.map((message) => {
          const mine = message.sender_id === user?.id;
          return (
            <div
              key={message.id}
              className={`max-w-[80%] break-words rounded-2xl border px-3 py-2 text-[15px] ${
                mine ? 'ml-auto border-teal-700 bg-teal-700 text-white' : 'border-slate-200 bg-white'
              }`}
            >
              {message.body}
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
          disabled={detail.blocked || sending}
          placeholder={detail.blocked ? t('chatThread.blockedPlaceholder') : t('chatThread.placeholder')}
          className="flex-1 rounded-xl border border-slate-200 px-3 py-2.5 text-[15px] outline-none focus:border-teal-600 disabled:bg-slate-100"
        />
        <Button onClick={() => void send()} disabled={detail.blocked || sending}>
          {t('chatThread.send')}
        </Button>
      </div>
    </div>
  );
}
