import { createBrowserRouter, Navigate, Outlet, useLocation } from 'react-router-dom';
/* eslint-disable react-refresh/only-export-components */
import { useAuth } from './AuthProvider';
import { AppLayout } from './AppLayout';
import { Splash } from '../components/ui';
import Login from '../pages/Login';
import AuthCallback from '../pages/AuthCallback';
import Onboarding from '../pages/Onboarding';
import Deck from '../pages/Deck';
import Interested from '../pages/Interested';
import Chats from '../pages/Chats';
import ChatThread from '../pages/ChatThread';
import Post from '../pages/Post';
import MyPosts from '../pages/MyPosts';
import Settings from '../pages/Settings';
import Blocked from '../pages/Blocked';
import Offline from '../pages/Offline';
import NotFound from '../pages/NotFound';
import AccountBlocked from '../pages/AccountBlocked';
import ModerationPage from '../moderation/ModerationPage';

function Protected() {
  const { loading, session, profile, standing } = useAuth();
  const location = useLocation();

  if (loading) return <Splash />;
  if (!session) return <Navigate to="/login" replace state={{ from: location.pathname }} />;
  if (standing && standing.standing !== 'active') {
    return <Navigate to="/account-blocked" replace />;
  }
  if (!profile && location.pathname !== '/onboarding') return <Navigate to="/onboarding" replace />;
  return <Outlet />;
}

function ModerationGate() {
  const { loading, session, profile, standing } = useAuth();

  if (loading) return <Splash />;
  if (!session) return <Navigate to="/" replace />;
  if (standing && standing.standing !== 'active') {
    return <Navigate to="/account-blocked" replace />;
  }
  if (!profile) return <Navigate to="/onboarding" replace />;
  return <Outlet />;
}

function AccountBlockedGate() {
  const { loading, session, standing } = useAuth();

  if (loading) return <Splash />;
  if (!session) return <Navigate to="/login" replace />;
  if (!standing || standing.standing === 'active') return <Navigate to="/deck" replace />;
  return <AccountBlocked />;
}

export const router = createBrowserRouter([
  { path: '/', element: <Navigate to="/deck" replace /> },
  { path: '/login', element: <Login /> },
  { path: '/auth/callback', element: <AuthCallback /> },
  { path: '/offline', element: <Offline /> },
  { path: '/account-blocked', element: <AccountBlockedGate /> },
  {
    element: <Protected />,
    children: [
      { path: '/onboarding', element: <Onboarding /> },
      {
        element: <AppLayout />,
        children: [
          { path: '/deck', element: <Deck /> },
          { path: '/interested', element: <Interested /> },
          { path: '/chats', element: <Chats /> },
          { path: '/chats/:threadId', element: <ChatThread /> },
          { path: '/post', element: <Post /> },
          { path: '/posts/mine', element: <MyPosts /> },
          { path: '/settings', element: <Settings /> },
          { path: '/settings/blocked', element: <Blocked /> },
        ],
      },
    ],
  },
  {
    element: <ModerationGate />,
    children: [{ path: '/moderation', element: <ModerationPage /> }],
  },
  { path: '*', element: <NotFound /> },
]);
