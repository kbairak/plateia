import { Link } from 'react-router-dom';

export default function NotFound() {
  return (
    <div className="mx-auto flex h-full max-w-md flex-col items-center justify-center gap-3 bg-slate-50 px-7 text-center">
      <h1 className="text-2xl font-extrabold">Not found</h1>
      <p className="text-sm text-slate-500">That page doesn't exist.</p>
      <Link to="/deck" className="font-semibold text-teal-700">
        Back to the deck
      </Link>
    </div>
  );
}
