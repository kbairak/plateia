import { RouterProvider } from 'react-router-dom';
import { DevUserSwitcher } from './DevUserSwitcher';
import { router } from '../app/router';
import { devLoginEnabled } from '../lib/auth/devLogin';

export function DevShell() {
  if (!devLoginEnabled) return <RouterProvider router={router} />;
  return (
    <div className="flex h-full flex-col">
      <DevUserSwitcher />
      <div className="min-h-0 flex-1">
        <RouterProvider router={router} />
      </div>
    </div>
  );
}
