import { createClient } from '@supabase/supabase-js';
import type { Request, RequestHandler } from 'express';
import { env } from './env.js';

// Server-side client used ONLY to verify caller access tokens (anon key, no
// session persistence). It never reads application data.
const authClient = createClient(env.SUPABASE_URL || 'http://localhost', env.SUPABASE_ANON_KEY || 'anon', {
  auth: { persistSession: false, autoRefreshToken: false },
});

export interface AuthedUser {
  id: string;
  email?: string;
}

export interface AuthedRequest extends Request {
  user?: AuthedUser;
}

export const requireUser: RequestHandler = async (req, res, next) => {
  const header = req.header('authorization') ?? '';
  const token = header.toLowerCase().startsWith('bearer ') ? header.slice(7).trim() : '';
  if (!token) {
    res.status(401).json({ error: 'missing_token' });
    return;
  }
  try {
    const { data, error } = await authClient.auth.getUser(token);
    if (error || !data?.user) {
      res.status(401).json({ error: 'invalid_token' });
      return;
    }
    (req as AuthedRequest).user = { id: data.user.id, email: data.user.email ?? undefined };
    next();
  } catch {
    res.status(401).json({ error: 'invalid_token' });
  }
};
