import { useEffect } from 'react';
import { useTranslation } from 'react-i18next';
import { motion, useReducedMotion } from 'framer-motion';

/**
 * Transient coach for the swipe deck: a semi-transparent gray hand (index up)
 * glides left↔right beneath a straight double-headed arrow, then the overlay
 * removes itself. Borderless and pointer-events-none so it never blocks or
 * dims the card. Rendered inside the card container, so it stays card-only.
 */
export function SwipeHelpOverlay({ open, onClose }: { open: boolean; onClose: () => void }) {
  const { t } = useTranslation();
  const reduceMotion = useReducedMotion();

  // Escape still dismisses early for keyboard users.
  useEffect(() => {
    if (!open) return;
    const onKey = (e: KeyboardEvent) => {
      if (e.key === 'Escape') onClose();
    };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, [open, onClose]);

  // Safety net: if the animation callback never fires, still clean up.
  useEffect(() => {
    if (!open) return;
    const timer = setTimeout(onClose, reduceMotion ? 1200 : 3200);
    return () => clearTimeout(timer);
  }, [open, onClose, reduceMotion]);

  if (!open) return null;

  return (
    <div
      className="pointer-events-none absolute inset-0 z-20 flex items-center justify-center"
      role="status"
      aria-live="polite"
      aria-label={t('swipe.helpAria')}
    >
      <div className="flex flex-col items-center">
        {/* Straight double arrow, pointing left and right */}
        <svg
          viewBox="0 0 160 24"
          className="mb-2 h-7 w-40 text-slate-500 opacity-50"
          fill="none"
          stroke="currentColor"
          strokeWidth={5}
          strokeLinecap="round"
          strokeLinejoin="round"
          aria-hidden="true"
        >
          <path d="M16 12 H144" />
          <path d="M26 4 L16 12 L26 20" />
          <path d="M134 4 L144 12 L134 20" />
        </svg>

        {/* Semi-transparent gray hand, index finger up; glides left↔right twice */}
        <motion.div
          animate={reduceMotion ? { x: 0 } : { x: [-72, 72, -72, 72, -72] }}
          transition={
            reduceMotion
              ? { duration: 0 }
              : { duration: 2.4, ease: 'easeInOut', times: [0, 0.25, 0.5, 0.75, 1] }
          }
          onAnimationComplete={onClose}
          className="select-none text-[92px] leading-none opacity-50 grayscale"
          role="img"
          aria-label={t('swipe.pointingHand')}
        >
          👆
        </motion.div>
      </div>
    </div>
  );
}
