# Infinite Task Tree v1.18.0: Admin-managed accounts + selective task sharing

This is an integration build, not a production-verified deployment. It retains the original HTML task views and adds username/password authentication, admin-managed accounts, private workspaces, task-subtree sharing, and optimistic document revisions.

## Setup
1. Back up your existing tasks using **Save HTML** in the original app before switching. The packaged HTML includes embedded example tasks; it does **not** automatically import browser-local tasks from a different origin.
2. In Supabase SQL Editor, run `schema.sql` for a new integration. Existing v1.17.0 installs should run `user-management-migration.sql`. These update only the `itt_*` objects and do not replace the older `task_tree_documents` tables.
3. Set `config.js` `anonKey` to your **publishable** key (`sb_publishable_...`). The URL is already set to the project URL you supplied. Do not put a secret or service-role key in this file.
4. In Vercel project settings, add `SUPABASE_URL`, `SUPABASE_ANON_KEY`, and `SUPABASE_SERVICE_ROLE_KEY` as server environment variables. The service-role key is used only by `/api/admin/users.js`; never put it in `config.js` or browser code.
5. Enable Email authentication in Supabase. In Authentication > URL Configuration set your Vercel production URL as the Site URL and Redirect URL. Email links are retained only for signing in existing accounts during migration.
6. Deploy `index.html`, `config.js`, `vercel.json`, and the `api` directory to Vercel (Framework: Other, no build command, output directory `.`). Keep the SQL files and README in the repository too.
7. For the first administrator, sign in with an existing account (email/password or the legacy email link). If there is no account yet, create one in Supabase Authentication > Users first. Then run this in Supabase SQL Editor, replacing the email with that account's current email:

   ```sql
   update public.itt_profiles set is_admin=true
   where user_id=(select id from auth.users where email='YOUR_EMAIL@example.com');
   ```
8. Use **User Control** to create username/password accounts, change Admin/Enabled/Can share permissions, reset passwords, or delete accounts. Resetting a legacy account changes its login address to its username; after that, sign in with the username and password. A disabled user is denied database RPC access, though a previously opened browser may still display cached data.
9. To share a task, the owner clicks **Share task**, enters the exact task title, recipient username, and `viewer` or `editor`. The recipient refreshes and chooses the shared subtree from the workspace selector.

## Design and limitations
- Each account has one private tree. Sharing grants access to the selected task **and its descendants**, not the whole tree. A shared subtree appears as its own workspace.
- New accounts use the internal Supabase address `username@itt.local`; users sign in with their username and password. They do not need a real email address.
- Admin account creation, password reset, and deletion require the Vercel server function and its server-only service-role secret. Never expose that secret to clients.
- Editors can update the shared subtree. Viewer writes are blocked in the database. The original UI does not fully disable all controls for viewers, so temporary unsaved changes may be visible until reload.
- The SQL uses revision checks: concurrent saves with a stale revision are rejected rather than silently overwriting another person's document. Export Save HTML before reloading after a conflict.
- **Realtime presence and broadcast are experimental**. Both users must open the same workspace topic to see online status and broadcasts. Owner's full-tree workspace and recipient's shared-subtree workspace are different topics, so automatic cross-workspace updates are not guaranteed. Reload the shared workspace to fetch the latest data.
- Sharing the task's subtree does not include separate cross-tree relationships, global checklist templates, or full progress history. Shared task-local checklists remain in the task JSON.
- The original app stores personal browser state in localStorage; switching accounts in the same browser can overwrite that local backup. Use separate browser profiles for testing and keep exported backups.
- The backend SQL has not been executed against your live Supabase project, and browser end-to-end authentication/collaboration has not been verified.
