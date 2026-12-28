import type { PostCard } from '../../lib/types';
import { Button } from '../ui';
import { PostMeta } from './PostMeta';

/** Scrollable list view over the same filtered posts as the card deck. */
export function PostList({
  posts,
  onInterested,
  onSkip,
  onReport,
}: {
  posts: PostCard[];
  onInterested: (post: PostCard) => void;
  onSkip: (post: PostCard) => void;
  onReport: (post: PostCard) => void;
}) {
  return (
    <ul className="space-y-3 p-4">
      {posts.map((post) => (
        <li key={post.post_id} className="rounded-2xl border border-slate-200 bg-white p-4">
          <p className="mb-3 break-words text-[16px] font-semibold leading-snug">{post.post_text}</p>
          <div className="mb-3 flex items-center justify-between">
            <PostMeta post={post} />
            <span className="text-[12px] text-slate-400">Anonymous</span>
          </div>
          <div className="flex gap-2">
            <Button size="sm" onClick={() => onInterested(post)}>
              Interested
            </Button>
            <Button size="sm" variant="ghost" onClick={() => onSkip(post)}>
              Skip
            </Button>
            <Button size="sm" variant="ghost" onClick={() => onReport(post)}>
              ⋯
            </Button>
          </div>
        </li>
      ))}
    </ul>
  );
}
