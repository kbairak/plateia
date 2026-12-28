import { Link } from 'react-router-dom';

export default function Offline() {
  return (
    <div className="mx-auto flex h-full max-w-md flex-col items-center justify-center gap-3 bg-slate-50 px-7 text-center">
      <h1 className="text-2xl font-extrabold">You're offline</h1>
      <p className="max-w-xs text-sm text-slate-500">
        Plateia keeps its shell cached, but live posts and chats need a connection.
      </p>
      <Link to="/deck" className="font-semibold text-teal-700">
        Back to the deck
      </Link>
    </div>
  );
}
