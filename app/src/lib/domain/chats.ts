export function chatsPostPath(postId: string): string {
  return `/chats?post=${encodeURIComponent(postId)}`;
}

export function chatsUserPath(userId: string, handle: string): string {
  return `/chats?user=${encodeURIComponent(userId)}&handle=${encodeURIComponent(handle)}`;
}
