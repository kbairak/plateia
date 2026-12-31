import type { PostCard } from '../../lib/types';
import { useTranslation } from 'react-i18next';
import { labelForLanguage } from '../../lib/domain/languages';

export function PostMeta({ post }: { post: PostCard }) {
  const { t } = useTranslation();
  return (
    <div className="flex flex-wrap items-center gap-1.5">
      {post.is_remote ? (
        <span className="rounded-full bg-teal-50 px-2 py-0.5 text-[11px] font-bold text-teal-700">{t('postMeta.remote')}</span>
      ) : (
        <span className="rounded-full bg-slate-100 px-2 py-0.5 text-[11px] font-bold text-slate-600">
          {post.area_label ?? t('postMeta.areaFallback')} · {post.distance_m != null ? t('postMeta.distance', { km: post.distance_m }) : '—'}
        </span>
      )}
      <span className="rounded-full bg-blue-50 px-2 py-0.5 text-[11px] font-bold text-blue-700">
        {labelForLanguage(post.lang)}
      </span>
      {post.nsfw && (
        <span className="rounded-full bg-red-50 px-2 py-0.5 text-[11px] font-bold text-red-700">{t('postMeta.nsfw')}</span>
      )}
    </div>
  );
}
