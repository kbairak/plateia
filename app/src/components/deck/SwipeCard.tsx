import { useRef, useState } from 'react';
import { useTranslation } from 'react-i18next';
import { motion, useMotionValue, useTransform, type PanInfo } from 'framer-motion';
import type { PostCard } from '../../lib/types';
import type { SwipeDirection } from '../../lib/types';
import { PostMeta } from './PostMeta';

const THRESHOLD = 85;
const VELOCITY_THRESHOLD = 500;

/**
 * Swipeable card. Drag is one input; the parent always renders Skip/Interested
 * buttons too (drag is never the only way to act).
 */
export function SwipeCard({
  post,
  onDecide,
  disabled,
  stacked = false,
}: {
  post: PostCard;
  onDecide: (direction: SwipeDirection) => void;
  disabled?: boolean;
  stacked?: boolean;
}) {
  const { t } = useTranslation();
  const x = useMotionValue(0);
  const rotate = useTransform(x, [-250, 250], [-12, 12]);
  const yesOpacity = useTransform(x, [20, 110], [0, 1]);
  const noOpacity = useTransform(x, [-20, -110], [0, 1]);
  const decided = useRef(false);
  const [dragging, setDragging] = useState(false);

  function handleEnd(_e: unknown, info: PanInfo) {
    setDragging(false);
    if (disabled || decided.current) return;
    if (info.offset.x > THRESHOLD || info.velocity.x > VELOCITY_THRESHOLD) {
      decided.current = true;
      onDecide('interested');
    } else if (info.offset.x < -THRESHOLD || info.velocity.x < -VELOCITY_THRESHOLD) {
      decided.current = true;
      onDecide('skipped');
    }
  }

  return (
    <motion.div
      style={{ x, rotate, touchAction: 'pan-y' }}
      drag={disabled ? false : 'x'}
      dragConstraints={{ left: 0, right: 0 }}
      dragElastic={0.6}
      dragSnapToOrigin
      onDragStart={() => setDragging(true)}
      onDragEnd={handleEnd}
      className={`absolute inset-x-4 top-4 flex min-h-[420px] flex-col rounded-2xl border border-slate-200 bg-white p-5 shadow-sm ${
        stacked ? 'pointer-events-none scale-[.98] opacity-60' : ''
      }`}
    >
      <motion.span
        style={{ opacity: yesOpacity }}
        className="pointer-events-none absolute left-1/2 top-1/2 z-10 -translate-x-1/2 -translate-y-1/2 rotate-[-8deg] whitespace-nowrap rounded-2xl border-4 border-teal-700 px-6 py-3 text-4xl font-extrabold tracking-widest text-teal-700"
      >
        {t('swipe.interested')}
      </motion.span>
      <motion.span
        style={{ opacity: noOpacity }}
        className="pointer-events-none absolute left-1/2 top-1/2 z-10 -translate-x-1/2 -translate-y-1/2 rotate-[8deg] whitespace-nowrap rounded-2xl border-4 border-red-700 px-6 py-3 text-4xl font-extrabold tracking-widest text-red-700"
      >
        {t('swipe.skip')}
      </motion.span>

      <PostMeta post={post} />
      <p className={`mt-4 break-words text-[20px] font-semibold leading-snug ${dragging ? 'select-none' : ''}`}>
        {post.post_text}
      </p>
      <div className="mt-auto flex items-center justify-between pt-4 text-[13px] text-slate-500">
        <span className="text-slate-400">{t('swipe.anonymous')}</span>
        <span>{t('swipe.interestCount', { count: post.interested_count })}</span>
      </div>
    </motion.div>
  );
}
