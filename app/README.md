# Plateia — web app

This directory holds the application (Vite + React SPA, Node/Express API, Supabase migrations).

**Setup, scripts, and instructions live in the repository root [README](../README.md).**

Quick reference:

```bash
npm install
cp .env.example .env.local
npx supabase start
npm run db:reset       # clean schema (no seed rows)
npm run db:seed        # optional: demo users + posts
npm run dev            # http://localhost:5178
```
