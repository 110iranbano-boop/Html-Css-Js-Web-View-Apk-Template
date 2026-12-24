-- Private member-to-management contact desk with configurable routing.
create table if not exists public.contact_routing (
  id uuid primary key default gen_random_uuid(),
  topic_key text not null check (topic_key in ('suggestion','criticism','complaint','manager_complaint','support','collaboration','membership','management','other')),
  section_key text not null check (section_key in ('general','library','forum','events','cafe','store','users','media')),
  manager_id uuid not null references auth.users(id) on delete restrict,
  updated_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(topic_key,section_key)
);

create table if not exists public.contact_requests (
  id uuid primary key default gen_random_uuid(),
  tracking_code text not null unique default ('SIM-' || upper(substr(replace(gen_random_uuid()::text,'-',''),1,10))),
  user_id uuid not null references auth.users(id) on delete cascade,
  topic_key text not null check (topic_key in ('suggestion','criticism','complaint','manager_complaint','support','collaboration','membership','management','other')),
  section_key text not null check (section_key in ('general','library','forum','events','cafe','store','users','media')),
  title text not null check (length(trim(title)) between 3 and 160),
  status text not null default 'new' check (status in ('new','in_progress','awaiting_user','answered','closed')),
  assigned_manager_id uuid references auth.users(id) on delete set null,
  last_message_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- Keep the topic constraint compatible with the dedicated manager-complaint routing branch.
-- Drop and recreate so this migration also repairs databases where the table already exists.
alter table public.contact_requests
  drop constraint if exists contact_requests_topic_key_check;
alter table public.contact_requests
  add constraint contact_requests_topic_key_check
  check (topic_key in ('suggestion','criticism','complaint','manager_complaint','support','collaboration','membership','management','other'));

create table if not exists public.contact_messages (
  id uuid primary key default gen_random_uuid(),
  request_id uuid not null references public.contact_requests(id) on delete cascade,
  author_id uuid not null references auth.users(id) on delete cascade,
  body text not null check (length(trim(body)) between 1 and 6000),
  is_internal boolean not null default false,
  attachment_paths text[] not null default '{}'::text[],
  created_at timestamptz not null default now()
);

create table if not exists public.contact_request_history (
  id bigint generated always as identity primary key,
  request_id uuid not null references public.contact_requests(id) on delete cascade,
  actor_id uuid references auth.users(id) on delete set null,
  action text not null check (action in ('created','status_changed','reassigned')),
  old_value text,
  new_value text,
  created_at timestamptz not null default now()
);

create index if not exists contact_requests_user_idx on public.contact_requests(user_id,created_at desc);
create index if not exists contact_requests_manager_idx on public.contact_requests(assigned_manager_id,status,updated_at desc);
create index if not exists contact_messages_request_idx on public.contact_messages(request_id,created_at);
create index if not exists contact_history_request_idx on public.contact_request_history(request_id,created_at);

create or replace function public.is_contact_super_admin()
returns boolean language sql stable security definer set search_path=public as $$
  select exists(select 1 from public.user_roles where user_id=auth.uid() and role='super_admin');
$$;

create or replace function public.can_access_contact_request(p_request_id uuid)
returns boolean language sql stable security definer set search_path=public as $$
  select exists(
    select 1 from public.contact_requests r
    where r.id=p_request_id
      and (r.user_id=auth.uid() or r.assigned_manager_id=auth.uid() or public.is_contact_super_admin())
  );
$$;

create or replace function public.can_manage_contact_request(p_request_id uuid)
returns boolean language sql stable security definer set search_path=public as $$
  select exists(
    select 1 from public.contact_requests r
    where r.id=p_request_id
      and (r.assigned_manager_id=auth.uid() or public.is_contact_super_admin())
  );
$$;

create or replace function public.apply_contact_routing()
returns trigger language plpgsql security definer set search_path=public as $$
begin
  if new.topic_key='manager_complaint' then
    select user_id into new.assigned_manager_id from public.user_roles where role='super_admin' limit 1;
  else
    select cr.manager_id into new.assigned_manager_id
    from public.contact_routing cr
    where cr.topic_key=new.topic_key and cr.section_key=new.section_key;
    if new.assigned_manager_id is null then
      select cr.manager_id into new.assigned_manager_id
      from public.contact_routing cr
      where cr.topic_key=new.topic_key and cr.section_key='general';
    end if;
  end if;
  insert into public.contact_request_history(request_id,actor_id,action,new_value)
  values(new.id,new.user_id,'created',coalesce(new.assigned_manager_id::text,'unassigned'));
  return new;
end;
$$;

drop trigger if exists contact_requests_route_on_insert on public.contact_requests;
create trigger contact_requests_route_on_insert before insert on public.contact_requests
for each row execute function public.apply_contact_routing();

create or replace function public.log_contact_request_changes()
returns trigger language plpgsql security definer set search_path=public as $$
begin
  if old.status is distinct from new.status then
    insert into public.contact_request_history(request_id,actor_id,action,old_value,new_value)
    values(new.id,auth.uid(),'status_changed',old.status,new.status);
  end if;
  if old.assigned_manager_id is distinct from new.assigned_manager_id then
    insert into public.contact_request_history(request_id,actor_id,action,old_value,new_value)
    values(new.id,auth.uid(),'reassigned',old.assigned_manager_id::text,new.assigned_manager_id::text);
  end if;
  new.updated_at=now();
  return new;
end;
$$;

drop trigger if exists contact_requests_log_changes on public.contact_requests;
create trigger contact_requests_log_changes before update on public.contact_requests
for each row execute function public.log_contact_request_changes();

create or replace function public.touch_contact_request_from_message()
returns trigger language plpgsql security definer set search_path=public as $$
begin
  update public.contact_requests set last_message_at=now(),updated_at=now(),
    status=case when new.is_internal then status when new.author_id=user_id then case when exists(select 1 from public.contact_messages m where m.request_id=new.request_id and m.id<>new.id) then 'in_progress' else status end else 'answered' end
  where id=new.request_id;
  return new;
end;
$$;

drop trigger if exists contact_messages_touch_request on public.contact_messages;
create trigger contact_messages_touch_request after insert on public.contact_messages
for each row execute function public.touch_contact_request_from_message();

alter table public.contact_routing enable row level security;
alter table public.contact_requests enable row level security;
alter table public.contact_messages enable row level security;
alter table public.contact_request_history enable row level security;

grant select,insert,update,delete on public.contact_routing to authenticated;
grant select,insert,update on public.contact_requests to authenticated;
grant select,insert,update on public.contact_messages to authenticated;
grant select on public.contact_request_history to authenticated;

drop policy if exists contact_routing_super_admin_all on public.contact_routing;
create policy contact_routing_super_admin_all on public.contact_routing
for all to authenticated using(public.is_contact_super_admin()) with check(public.is_contact_super_admin());

drop policy if exists contact_requests_read_related on public.contact_requests;
create policy contact_requests_read_related on public.contact_requests
for select to authenticated using(user_id=auth.uid() or assigned_manager_id=auth.uid() or public.is_contact_super_admin());

drop policy if exists contact_requests_create_self on public.contact_requests;
create policy contact_requests_create_self on public.contact_requests
for insert to authenticated with check(user_id=auth.uid());

drop policy if exists contact_requests_update_managers on public.contact_requests;
create policy contact_requests_update_managers on public.contact_requests
for update to authenticated using(assigned_manager_id=auth.uid() or public.is_contact_super_admin())
with check(assigned_manager_id=auth.uid() or public.is_contact_super_admin());

drop policy if exists contact_messages_read_related on public.contact_messages;
create policy contact_messages_read_related on public.contact_messages
for select to authenticated using(
  public.can_access_contact_request(request_id)
  and (not is_internal or public.can_manage_contact_request(request_id))
);

drop policy if exists contact_messages_insert_related on public.contact_messages;
create policy contact_messages_insert_related on public.contact_messages
for insert to authenticated with check(
  author_id=auth.uid()
  and (
    (not is_internal and exists(select 1 from public.contact_requests r where r.id=request_id and r.user_id=auth.uid()))
    or public.can_manage_contact_request(request_id)
  )
);

drop policy if exists contact_messages_update_own_attachment on public.contact_messages;
create policy contact_messages_update_own_attachment on public.contact_messages
for update to authenticated using(
  author_id=auth.uid() and public.can_access_contact_request(request_id)
) with check(
  author_id=auth.uid() and public.can_access_contact_request(request_id)
);

drop policy if exists contact_history_read_related on public.contact_request_history;
create policy contact_history_read_related on public.contact_request_history
for select to authenticated using(public.can_access_contact_request(request_id));

insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values('contact-request-images','contact-request-images',false,5242880,array['image/jpeg','image/png','image/webp']::text[])
on conflict(id) do update set public=false,file_size_limit=5242880,allowed_mime_types=array['image/jpeg','image/png','image/webp']::text[];

drop policy if exists contact_images_read_related on storage.objects;
create policy contact_images_read_related on storage.objects for select to authenticated
using(bucket_id='contact-request-images' and public.can_access_contact_request(split_part(name,'/',1)::uuid));

drop policy if exists contact_images_insert_related on storage.objects;
create policy contact_images_insert_related on storage.objects for insert to authenticated
with check(bucket_id='contact-request-images'
  and split_part(name,'/',2)=auth.uid()::text
  and public.can_access_contact_request(split_part(name,'/',1)::uuid));

drop policy if exists contact_images_delete_related on storage.objects;
create policy contact_images_delete_related on storage.objects for delete to authenticated
using(bucket_id='contact-request-images'
  and split_part(name,'/',2)=auth.uid()::text
  and public.can_access_contact_request(split_part(name,'/',1)::uuid));

grant execute on function public.is_contact_super_admin() to authenticated;
grant execute on function public.can_access_contact_request(uuid) to authenticated;
grant execute on function public.can_manage_contact_request(uuid) to authenticated;

-- Dedicated in-app notifications for contact conversations.
create table if not exists public.contact_notifications (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  request_id uuid not null references public.contact_requests(id) on delete cascade,
  title text not null,
  body text,
  is_read boolean not null default false,
  created_at timestamptz not null default now()
);
create index if not exists contact_notifications_user_idx on public.contact_notifications(user_id,is_read,created_at desc);
alter table public.contact_notifications enable row level security;
grant select,update on public.contact_notifications to authenticated;
drop policy if exists contact_notifications_read_own on public.contact_notifications;
create policy contact_notifications_read_own on public.contact_notifications for select to authenticated using(user_id=auth.uid());
drop policy if exists contact_notifications_update_own on public.contact_notifications;
create policy contact_notifications_update_own on public.contact_notifications for update to authenticated using(user_id=auth.uid()) with check(user_id=auth.uid());

create or replace function public.notify_contact_message()
returns trigger language plpgsql security definer set search_path=public as $$
declare target_user uuid; ticket text;
begin
  select user_id,tracking_code into target_user,ticket from public.contact_requests where id=new.request_id;
  if target_user is not null and target_user<>new.author_id and not new.is_internal then
    insert into public.contact_notifications(user_id,request_id,title,body)
    values(target_user,new.request_id,'پاسخ جدید از مدیران','برای پرونده '||ticket||' پاسخ جدیدی ثبت شده است.');
  end if;
  return new;
end;
$$;
drop trigger if exists contact_message_notify_member on public.contact_messages;
create trigger contact_message_notify_member after insert on public.contact_messages
for each row execute function public.notify_contact_message();

create or replace function public.notify_contact_status()
returns trigger language plpgsql security definer set search_path=public as $$
begin
  if old.status is distinct from new.status then
    insert into public.contact_notifications(user_id,request_id,title,body)
    values(new.user_id,new.id,'تغییر وضعیت درخواست','وضعیت پرونده '||new.tracking_code||' به «'||new.status||'» تغییر کرد.');
  end if;
  return new;
end;
$$;
drop trigger if exists contact_request_status_notify_member on public.contact_requests;
create trigger contact_request_status_notify_member after update on public.contact_requests
for each row execute function public.notify_contact_status();

-- Messages are append-only; members cannot rewrite internal flags or message content.
revoke update on public.contact_messages from authenticated;
drop policy if exists contact_messages_update_own_attachment on public.contact_messages;
-- Notifications expose only their read flag to the owning member.
revoke update on public.contact_notifications from authenticated;
grant update(is_read) on public.contact_notifications to authenticated;

-- Allow cleanup only for an empty request owned by the member (e.g. failed first-message upload).
grant delete on public.contact_requests to authenticated;
drop policy if exists contact_requests_delete_empty_self on public.contact_requests;
create policy contact_requests_delete_empty_self on public.contact_requests
for delete to authenticated using(
  user_id=auth.uid()
  and not exists(select 1 from public.contact_messages m where m.request_id=contact_requests.id)
);

create or replace function public.notify_contact_status()
returns trigger language plpgsql security definer set search_path=public as $$
begin
  if old.status is distinct from new.status
     and old.last_message_at is not distinct from new.last_message_at
     and auth.uid() is distinct from new.user_id then
    insert into public.contact_notifications(user_id,request_id,title,body)
    values(new.user_id,new.id,'تغییر وضعیت درخواست','وضعیت پرونده '||new.tracking_code||' به «'||new.status||'» تغییر کرد.');
  end if;
  return new;
end;
$$;

-- Public directory contains only manager display names and assigned service areas (no contact details).
create or replace view public.contact_public_managers as
select distinct p.id,p.display_name,coalesce(cr.section_key,'general') as section_key
from public.profiles p
join public.user_roles ur on ur.user_id=p.id
left join public.contact_routing cr on cr.manager_id=p.id
where ur.role in ('admin','super_admin');
grant select on public.contact_public_managers to anon,authenticated;
