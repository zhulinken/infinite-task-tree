# Infinite Task Tree v1.16.0, live collaboration + presence

## Step-by-step deployment
1. **Back up** your original app: open it in the browser with your saved data and click Save HTML. The ZIP contains example tasks, not your existing browser data.
2. Create a project at https://supabase.com/dashboard. Save its Project URL and **publishable** API key from Connect / Project Settings > API Keys. Never use a secret or service-role key in browser code.
3. In Supabase **SQL Editor**, paste and run the complete `schema.sql`. For an existing v1.15 deployment, run the full script too. If a policy already exists, drop the named Realtime policies before rerunning that portion.
4. Supabase **Authentication > Providers > Email**: enable Email OTP/magic link. Later configure Authentication > URL Configuration: Site URL and Redirect URLs to the final Vercel URL.
5. In Supabase **Database > Publications**, enable `task_tree_documents` under `supabase_realtime`. Realtime Postgres Changes requires this publication, read permissions and RLS.
6. Edit `config.js`: replace `YOUR_SUPABASE_PROJECT_URL` and `YOUR_SUPABASE_PUBLISHABLE_KEY` with the actual values.
7. Extract the ZIP. Push `index.html`, `config.js`, `schema.sql`, `vercel.json`, `README.md` to a GitHub repository. In Vercel > Add New > Project, import repository, select Framework Preset **Other**, leave Build Command blank and Output Directory `.`. Deploy.
8. Copy Vercel's production URL into Supabase Authentication > URL Configuration, then open the site and sign in by email magic link.
9. Ask a second person to sign in once. As owner, click **Share tree**, enter their email, choose `editor` or `viewer`. They refresh and select your shared tree from the workspace dropdown.
10. Both users select the same tree. Click **Members** to see online/offline and edit a task on device A; verify device B updates without refresh after cloud save (typically about 1 second plus network time).

## Important behavior
- Presence shows users currently connected to the selected tree; offline means no live connection to that tree, not necessarily signed out of the app. Presence status is not an account-wide activity tracker.
- Cloud updates are debounced 1 second. Realtime notifies connected users and reloads the saved document. This is near-real-time, not per-keystroke character collaboration.
- Current storage is a whole-document last-write-wins JSON snapshot. Simultaneous editing can overwrite changes; the pending-edit guard only reduces this risk. Use sequential edits until versioned conflict handling is implemented.
- Each user's private tree may be shared as a whole, not individual branches. The UI for viewers may show temporary local edits, but Supabase RLS blocks saving them.
- Realtime channels are private with membership-based authorization. Do not switch them to public channels, which would leak online presence.
- No deployed end-to-end test has been performed. JavaScript syntax was checked locally.
