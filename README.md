# Infinite Task Tree v1.17.0: Admin + selective task sharing

This is an **initial integration build**, not a production-verified deployment. It retains the original HTML task views and adds a cloud authentication layer, private workspaces, task-subtree sharing, administrator controls, and optimistic document revisions.

## Setup
1. Back up your existing tasks using **Save HTML** in the original app before switching. The packaged HTML includes embedded example tasks; it does **not** automatically import browser-local tasks from a different origin.
2. In Supabase SQL Editor, run `schema.sql` in your project. This creates new `itt_*` tables/functions and does not replace the older `task_tree_documents` tables.
3. Set `config.js` `anonKey` to your **publishable** key (`sb_publishable_...`). The URL has already been set to the project URL you supplied. Do not put a secret or service-role key in this file.
4. Enable Email authentication (normally enabled by default). In Supabase Authentication > URL Configuration set your Vercel production URL as Site URL and Redirect URL.
5. Upload `index.html`, `config.js`, `vercel.json` to the root of a GitHub repository and import it into Vercel (Framework: Other, no build command, output directory `.`). The SQL and README may also be kept in the repository.
6. Open the deployed app, click **Sign in**, follow the magic link. On first use, accept the prompt to upload the current browser tasks if appropriate.
7. To make your account administrator, run this in Supabase SQL Editor **after signing in once**, replacing the email with your own:

   ```sql
   update public.itt_profiles set is_admin=true
   where user_id=(select id from auth.users where email='YOUR_EMAIL@example.com');
   ```
8. Click **User Control** to manage Admin, Enabled, and Can share privileges. A disabled user is denied database RPC access, though a previously opened browser may still display cached data.
9. To share a task: the recipient signs in once; the owner clicks **Share task**, enters the exact task title, recipient email and `viewer` or `editor`. Recipient refreshes and chooses the shared subtree from the workspace selector.

## Design and limitations
- Each account has one private tree. Sharing grants access to the selected task **and its descendants**, not the whole tree. A shared subtree appears as its own workspace.
- Editors can update the shared subtree. Viewer writes are blocked in the database. The original UI does not fully disable all controls for viewers, so temporary unsaved changes may be visible until reload.
- The SQL uses revision checks: concurrent saves with a stale revision are rejected rather than silently overwriting another person's document. Export Save HTML before reloading after a conflict.
- **Realtime presence and broadcast are experimental**. Both users must open the same workspace topic to see online status and broadcasts. Owner's full-tree workspace and recipient's shared-subtree workspace are different topics, so automatic cross-workspace updates are not guaranteed. Reload the shared workspace to fetch the latest data.
- Sharing the task's subtree does not include separate cross-tree relationships, global checklist templates, or full progress history. Shared task-local checklists remain in the task JSON.
- The original app stores personal browser state in localStorage; switching accounts in the same browser can overwrite that local backup. Use separate browser profiles for testing and keep exported backups.
- The backend SQL has not been executed against your live Supabase project, and browser end-to-end collaboration has not been verified. JavaScript syntax was checked locally.
