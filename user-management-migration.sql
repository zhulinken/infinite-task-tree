-- Infinite Task Tree v1.18.0 user-management migration.
-- Run as project database owner in Supabase SQL Editor for an existing v1.17.0 install.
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

revoke all on function public.itt_workspaces() from public;
revoke all on function public.itt_share(uuid,text,text) from public;
revoke all on function public.itt_members(uuid,text) from public;
revoke all on function public.itt_admin_users() from public;
grant execute on function public.itt_workspaces() to authenticated;
grant execute on function public.itt_share(uuid,text,text) to authenticated;
grant execute on function public.itt_members(uuid,text) to authenticated;
grant execute on function public.itt_admin_users() to authenticated;
revoke execute on function public.itt_bootstrap() from authenticated;
