import express, { type Express } from 'express';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import geocodeRouter from './routes/geocode.js';

export function createApp(): Express {
  const app = express();
  app.disable('x-powered-by');
  app.use(express.json({ limit: '32kb' }));

  app.get('/api/health', (_req, res) => {
    res.json({ ok: true });
  });

  app.use('/api', geocodeRouter);

  return app;
}

export function serveStatic(app: Express): void {
  const distDir = path.resolve(process.cwd(), 'dist');
  app.use(express.static(distDir));
  // SPA fallback for non-API GETs only — never shadow /api.
  app.get(/^(?!\/api).*/, (_req, res) => {
    res.sendFile(path.join(distDir, 'index.html'));
  });
}

const invokedDirectly =
  !!process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url);

if (invokedDirectly) {
  const app = createApp();
  serveStatic(app);
  const port = Number(process.env.PORT ?? 8787);
  app.listen(port, () => {
    console.log(`Plateia API listening on http://localhost:${port}`);
  });
}
