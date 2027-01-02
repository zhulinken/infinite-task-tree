-- Infinite Task Tree v1.18.0. Run as project database owner in Supabase SQL Editor.
create table if not exists public.itt_profiles (
 user_id uuid primary key references auth.users(id) on delete cascade,
 username text unique,
 is_admin boolean not null default false,
 enabled boolean not null default true,
 can_share boolean not null default true
);
alter table public.itt_profiles add column if not exists username text;
with raw_usernames as (
 select p.user_id,
  regexp_replace(lower(split_part(coalesce(u.email,''),'@',1)),'[^a-z0-9._-]','','g') as base
 from public.itt_profiles p left join auth.users u on u.id=p.user_id
 where p.username is null
), ranked_usernames as (
 select user_id,base,count(*) over(partition by left(base,32)) as name_count
 from raw_usernames
)
update public.itt_profiles p
set username=case
 when length(r.base)<3 or r.base !~ '^[a-z0-9]' then 'user_'||substr(replace(r.user_id::text,'-',''),1,12)
 when r.name_count=1 then left(r.base,32)
 else left(r.base,19)||'_'||substr(replace(r.user_id::text,'-',''),1,12)
end
from ranked_usernames r where p.user_id=r.user_id;
alter table public.itt_profiles alter column username set not null;
create unique index if not exists itt_profiles_username_key on public.itt_profiles(username);
create table if not exists public.itt_documents (
 owner_id uuid primary key references auth.users(id) on delete cascade,
 payload jsonb not null,
 revision bigint not null default 1,
 updated_at timestamptz not null default now()
);
create table if not exists public.itt_task_shares (
 owner_id uuid not null references auth.users(id) on delete cascade,
 task_id uuid not null,
 member_id uuid not null references auth.users(id) on delete cascade,
 access_role text not null check (access_role in ('viewer','editor')),
 primary key(owner_id,task_id,member_id),check(owner_id<>member_id)
);
alter table public.itt_profiles enable row level security;
alter table public.itt_documents enable row level security;
alter table public.itt_task_shares enable row level security;
-- No direct browser table access. All operations go through checked RPC functions.
revoke all on public.itt_profiles,public.itt_documents,public.itt_task_shares from anon,authenticated;

create or replace function public.itt_allowed(p_user uuid)
returns boolean language sql stable security definer set search_path='' as $$
 select p_user=(select auth.uid()) and exists(select 1 from public.itt_profiles p where p.user_id=p_user and p.enabled);
$$;
create or replace function public.itt_admin()
returns boolean language sql stable security definer set search_path='' as $$
 select exists(select 1 from public.itt_profiles p where p.user_id=(select auth.uid()) and p.enabled and p.is_admin);
$$;
create or replace function public.itt_bootstrap()
returns trigger language plpgsql security definer set search_path='' as $$
declare base text;
begin
 base:=left(regexp_replace(lower(coalesce(nullif(new.raw_user_meta_data->>'username',''),split_part(coalesce(new.email,''),'@',1))),'[^a-z0-9._-]','','g'),32);
 if length(base)<3 or base !~ '^[a-z0-9]' then base:='user_'||substr(replace(new.id::text,'-',''),1,12);end if;
 if exists(select 1 from public.itt_profiles p where p.username=base) then
  base:=left(base,19)||'_'||substr(replace(new.id::text,'-',''),1,12);
 end if;
 insert into public.itt_profiles(user_id,username) values(new.id,base) on conflict do nothing;
 return new;
end; $$;
drop trigger if exists itt_new_user on auth.users;
create trigger itt_new_user after insert on auth.users for each row execute function public.itt_bootstrap();
insert into public.itt_profiles(user_id,username)
select u.id,'user_'||substr(replace(u.id::text,'-',''),1,12)
from auth.users u where not exists(select 1 from public.itt_profiles p where p.user_id=u.id)
on conflict do nothing;

-- Private task subtree lookup, recursive in JSON. Returns null if not found.
create or replace function public.itt_find_node(nodes jsonb,target text)
returns jsonb language plpgsql immutable set search_path='' as $$
declare n jsonb; hit jsonb;
begin
 if jsonb_typeof(nodes)<>'array' then return null; end if;
 for n in select value from jsonb_array_elements(nodes) loop
  if n->>'id'=target then return n; end if;
  hit:=public.itt_find_node(n->'children',target);
  if hit is not null then return hit; end if;
 end loop;
 return null;
end; $$;
-- Replace one subtree, preserving all other tasks. Task id is immutable.
create or replace function public.itt_replace_node(nodes jsonb,target text,replacement jsonb)
returns jsonb language plpgsql immutable set search_path='' as $$
declare n jsonb; output jsonb:='[]'::jsonb;
begin
 for n in select value from jsonb_array_elements(coalesce(nodes,'[]'::jsonb)) loop
  if n->>'id'=target then output:=output||jsonb_build_array(replacement);
  else output:=output||jsonb_build_array(jsonb_set(n,'{children}',public.itt_replace_node(coalesce(n->'children','[]'::jsonb),target,replacement)));end if;
 end loop;
 return output;
end; $$;

drop function if exists public.itt_workspaces();
create function public.itt_workspaces()
returns table(owner_id uuid,owner_username text,task_id uuid,task_title text,access_role text)
language plpgsql stable security definer set search_path='' as $$
begin
 if not public.itt_allowed((select auth.uid())) then raise exception 'Account disabled';end if;
 return query select s.owner_id,p.username,s.task_id,
 coalesce(public.itt_find_node(d.payload->'tree',s.task_id::text)->>'title','Shared task'),s.access_role
 from public.itt_task_shares s join public.itt_profiles p on p.user_id=s.owner_id
 join public.itt_documents d on d.owner_id=s.owner_id
 where s.member_id=(select auth.uid());
end; $$;

create or replace function public.itt_load(p_owner uuid,p_task text default null)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare d public.itt_documents%rowtype; node jsonb;
begin
 if not public.itt_allowed((select auth.uid())) then raise exception 'Account disabled';end if;
 if p_owner<>(select auth.uid()) and not exists(select 1 from public.itt_task_shares s where s.owner_id=p_owner and s.member_id=(select auth.uid()) and s.task_id::text=p_task) then raise exception 'Access denied';end if;
 select * into d from public.itt_documents where owner_id=p_owner;
 if not found then return null;end if;
 if p_owner=(select auth.uid()) and p_task is null then return jsonb_build_object('payload',d.payload,'version',d.revision);end if;
 node:=public.itt_find_node(d.payload->'tree',p_task);
 if node is null then raise exception 'Shared task no longer exists';end if;
 return jsonb_build_object('payload',jsonb_build_object('tree',jsonb_build_array(node),'deletedIds','[]'::jsonb,'bin','[]'::jsonb,'relationships','[]'::jsonb,'checklists','[]'::jsonb,'history','{}'::jsonb),'version',d.revision);
end; $$;

create or replace function public.itt_save(p_owner uuid,p_task text,p_expected bigint,p_payload jsonb)
returns bigint language plpgsql security definer set search_path='' as $$
declare d public.itt_documents%rowtype; subtree jsonb; next_version bigint;
begin
 if not public.itt_allowed((select auth.uid())) then raise exception 'Account disabled';end if;
 if jsonb_typeof(p_payload->'tree')<>'array' then raise exception 'Invalid task payload';end if;
 if p_owner=(select auth.uid()) and p_task is null then
  insert into public.itt_documents(owner_id,payload) values(p_owner,p_payload) on conflict do nothing;
  update public.itt_documents set payload=p_payload,revision=revision+1,updated_at=now()
  where owner_id=p_owner and revision=case when p_expected=0 then 1 else p_expected end returning revision into next_version;
 else
  if not exists(select 1 from public.itt_task_shares s where s.owner_id=p_owner and s.member_id=(select auth.uid()) and s.task_id::text=p_task and s.access_role='editor') then raise exception 'Editor access required';end if;
  if jsonb_array_length(p_payload->'tree')<>1 then raise exception 'Cannot add or remove shared roots';end if;
  subtree:=p_payload->'tree'->0;
  if subtree->>'id'<>p_task then raise exception 'Shared task ID cannot change';end if;
  select * into d from public.itt_documents where owner_id=p_owner for update;
  if not found or d.revision<>p_expected then raise exception 'Conflict: another user saved changes. Export local backup before reloading';end if;
  if public.itt_find_node(d.payload->'tree',p_task) is null then raise exception 'Shared task was deleted';end if;
  update public.itt_documents set payload=jsonb_set(d.payload,'{tree}',public.itt_replace_node(d.payload->'tree',p_task,subtree)),revision=revision+1,updated_at=now()
  where owner_id=p_owner returning revision into next_version;
 end if;
 if next_version is null then raise exception 'Conflict: document changed since last load';end if;
 return next_version;
end; $$;

create or replace function public.itt_share(p_task uuid,p_email text,p_role text)
returns void language plpgsql security definer set search_path='' as $$
declare target uuid;
begin
 if not public.itt_allowed((select auth.uid())) or not exists(select 1 from public.itt_profiles where user_id=(select auth.uid()) and can_share) then raise exception 'Sharing not allowed';end if;
 if p_role not in ('viewer','editor') then raise exception 'Invalid role';end if;
 if not exists(select 1 from public.itt_documents d where d.owner_id=(select auth.uid()) and public.itt_find_node(d.payload->'tree',p_task::text) is not null) then raise exception 'Task not saved in cloud';end if;
 select user_id into target from public.itt_profiles where lower(username)=lower(trim(p_email));
 if target is null then select id into target from auth.users where lower(email)=lower(trim(p_email));end if;
 if target is null or target=(select auth.uid()) then raise exception 'User must sign in once before invitation';end if;
 insert into public.itt_task_shares(owner_id,task_id,member_id,access_role) values((select auth.uid()),p_task,target,p_role)
 on conflict(owner_id,task_id,member_id) do update set access_role=excluded.access_role;
end; $$;

drop function if exists public.itt_members(uuid,text);
create function public.itt_members(p_owner uuid,p_task text)
returns table(user_id uuid,username text,access_role text)
language plpgsql stable security definer set search_path='' as $$
begin
 if not public.itt_allowed((select auth.uid())) then raise exception 'Account disabled';end if;
 if p_owner<>(select auth.uid()) and not exists(select 1 from public.itt_task_shares s where s.owner_id=p_owner and s.member_id=(select auth.uid()) and s.task_id::text=p_task) then raise exception 'Access denied';end if;
 return query select p.user_id,p.username,'owner'::text from public.itt_profiles p where p.user_id=p_owner
 union all select p.user_id,p.username,s.access_role from public.itt_task_shares s join public.itt_profiles p on p.user_id=s.member_id
 where s.owner_id=p_owner and (p_task is null or s.task_id::text=p_task);
end; $$;

drop function if exists public.itt_admin_users();
create function public.itt_admin_users()
returns table(user_id uuid,username text,is_admin boolean,enabled boolean,can_share boolean)
language plpgsql stable security definer set search_path='' as $$
begin
 if not public.itt_admin() then raise exception 'Admin only';end if;
 return query select p.user_id,p.username,p.is_admin,p.enabled,p.can_share from public.itt_profiles p order by p.username;
end; $$;
create or replace function public.itt_admin_update(p_user uuid,p_admin boolean,p_enabled boolean,p_share boolean)
returns void language plpgsql security definer set search_path='' as $$
begin
 if not public.itt_admin() then raise exception 'Admin only';end if;
 if p_user=(select auth.uid()) and (not p_admin or not p_enabled) then raise exception 'Cannot revoke your own admin access';end if;
 update public.itt_profiles set is_admin=p_admin,enabled=p_enabled,can_share=p_share where user_id=p_user;
end; $$;

-- Realtime authorization for selected private task channels.
create or replace function public.itt_realtime_access(topic text)
returns boolean language plpgsql stable security definer set search_path='' as $$
declare parts text[]; owner uuid; task text;
begin
 if not public.itt_allowed((select auth.uid())) then return false;end if;
 parts:=string_to_array(topic,':');
 if array_length(parts,1)<>3 or parts[1]<>'itt' then return false;end if;
 begin owner:=parts[2]::uuid;exception when others then return false;end;
 task:=parts[3];
 if owner=(select auth.uid()) then return true;end if;
 return exists(select 1 from public.itt_task_shares s where s.owner_id=owner and s.member_id=(select auth.uid()) and s.task_id::text=task);
end; $$;
create policy "ITT private realtime receive" on realtime.messages for select to authenticated using (public.itt_realtime_access(realtime.topic()));
create policy "ITT private realtime send" on realtime.messages for insert to authenticated with check (public.itt_realtime_access(realtime.topic()));

-- Functions callable only by authenticated users; all data access is checked inside RPC.
do $$ declare f record; begin
 for f in select p.oid::regprocedure as signature from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname like 'itt_%' loop
  execute format('revoke all on function %s from public',f.signature);
  execute format('grant execute on function %s to authenticated',f.signature);
 end loop;
end $$;
-- Bootstrap trigger is invoked by the database, not by clients.
revoke execute on function public.itt_bootstrap() from authenticated;
-- Promote your first admin AFTER signing in once. Replace with your own account email:
-- update public.itt_profiles set is_admin=true where user_id=(select id from auth.users where email='YOUR_EMAIL@example.com');
