-- Run in a new Supabase project, or after v1.14.0 schema.
create table if not exists public.task_tree_documents (
 user_id uuid primary key references auth.users(id) on delete cascade,
 data jsonb not null default '{}'::jsonb,
 updated_at timestamptz not null default now()
);
create table if not exists public.task_tree_shares (
 owner_id uuid not null references auth.users(id) on delete cascade,
 member_id uuid not null references auth.users(id) on delete cascade,
 access_role text not null check (access_role in ('editor','viewer')),
 primary key(owner_id,member_id),
 check(owner_id<>member_id)
);
alter table public.task_tree_documents enable row level security;
alter table public.task_tree_shares enable row level security;
-- Avoid RLS recursion by using a SECURITY DEFINER membership helper.
create or replace function public.can_access_tree(tree_owner uuid, edit_required boolean default false)
returns boolean language sql stable security definer set search_path = '' as $$
 select (select auth.uid()) = tree_owner or exists (
 select 1 from public.task_tree_shares s where s.owner_id=tree_owner
 and s.member_id=(select auth.uid()) and (not edit_required or s.access_role='editor'));
$$;
revoke all on function public.can_access_tree(uuid,boolean) from public;
grant execute on function public.can_access_tree(uuid,boolean) to authenticated;
drop policy if exists "Users read own task tree" on public.task_tree_documents;
drop policy if exists "Users insert own task tree" on public.task_tree_documents;
drop policy if exists "Users update own task tree" on public.task_tree_documents;
create policy "Read accessible trees" on public.task_tree_documents for select to authenticated using (public.can_access_tree(user_id,false));
create policy "Create own tree" on public.task_tree_documents for insert to authenticated with check ((select auth.uid())=user_id);
create policy "Edit accessible trees" on public.task_tree_documents for update to authenticated using (public.can_access_tree(user_id,true)) with check (public.can_access_tree(user_id,true));
create policy "Read my shares" on public.task_tree_shares for select to authenticated using (member_id=(select auth.uid()) or owner_id=(select auth.uid()));
-- Invite only existing Supabase Auth accounts. Do not expose auth.users to clients.
create or replace function public.share_my_tree(invite_email text, invite_role text)
returns void language plpgsql security definer set search_path = '' as $$
declare target_id uuid;
begin
 if (select auth.uid()) is null then raise exception 'Not authenticated'; end if;
 if invite_role not in ('editor','viewer') then raise exception 'Invalid role'; end if;
 select id into target_id from auth.users where lower(email)=lower(trim(invite_email));
 if target_id is null then raise exception 'User must sign in once before being invited'; end if;
 if target_id=(select auth.uid()) then raise exception 'Cannot invite yourself'; end if;
 insert into public.task_tree_shares(owner_id,member_id,access_role)
 values ((select auth.uid()),target_id,invite_role)
 on conflict(owner_id,member_id) do update set access_role=excluded.access_role;
end; $$;
revoke all on function public.share_my_tree(text,text) from public;
grant execute on function public.share_my_tree(text,text) to authenticated;
create or replace function public.list_shared_trees()
returns table(owner_id uuid,owner_email text,access_role text)
language sql stable security definer set search_path = '' as $$
 select s.owner_id, u.email::text, s.access_role from public.task_tree_shares s
 join auth.users u on u.id=s.owner_id where s.member_id=(select auth.uid());
$$;
revoke all on function public.list_shared_trees() from public;
grant execute on function public.list_shared_trees() to authenticated;
-- For realtime updates, enable the table in Supabase Dashboard > Database > Publications > supabase_realtime.

-- Allow only members of a tree to join its private Realtime channel.
create policy "Tree members may receive realtime" on realtime.messages
for select to authenticated using (
 split_part(realtime.topic(),':',1)='tree'
 and public.can_access_tree(split_part(realtime.topic(),':',2)::uuid,false)
);
create policy "Tree members may send presence" on realtime.messages
for insert to authenticated with check (
 split_part(realtime.topic(),':',1)='tree'
 and public.can_access_tree(split_part(realtime.topic(),':',2)::uuid,false)
);
create or replace function public.list_tree_members(tree_owner uuid)
returns table(member_id uuid,member_email text,access_role text)
language plpgsql stable security definer set search_path = '' as $$
begin
 if not public.can_access_tree(tree_owner,false) then raise exception 'Not authorized'; end if;
 return query
 select u.id,u.email::text,'owner'::text from auth.users u where u.id=tree_owner
 union all
 select s.member_id,u.email::text,s.access_role from public.task_tree_shares s
 join auth.users u on u.id=s.member_id where s.owner_id=tree_owner;
end; $$;
revoke all on function public.list_tree_members(uuid) from public;
grant execute on function public.list_tree_members(uuid) to authenticated;
