-- Private notifications sent by super administrators to selected members.
begin;

create table if not exists public.admin_notifications (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  sender_id uuid references auth.users(id) on delete set null,
  title text not null check (length(trim(title)) between 1 and 120),
  body text not null check (length(trim(body)) between 1 and 4000),
  link_url text,
  is_read boolean not null default false,
  created_at timestamptz not null default now(),
  read_at timestamptz
);

create index if not exists admin_notifications_user_idx
  on public.admin_notifications(user_id,is_read,created_at desc);

alter table public.admin_notifications enable row level security;
revoke all on public.admin_notifications from anon, authenticated;
grant select on public.admin_notifications to authenticated;
grant update(is_read,read_at) on public.admin_notifications to authenticated;

drop policy if exists admin_notifications_read_own on public.admin_notifications;
create policy admin_notifications_read_own
  on public.admin_notifications for select to authenticated
  using (user_id=auth.uid());

drop policy if exists admin_notifications_update_own on public.admin_notifications;
create policy admin_notifications_update_own
  on public.admin_notifications for update to authenticated
  using (user_id=auth.uid())
  with check (user_id=auth.uid());

create or replace function public.admin_list_notification_recipients()
returns table(
  id uuid,
  display_name text,
  phone text,
  username text,
  is_suspended boolean,
  recipient_group text
)
language plpgsql
stable
security definer
set search_path=public
as $$
begin
  if not exists (
    select 1 from public.user_roles
    where user_id=auth.uid() and role='super_admin'
  ) then
    raise exception 'فقط مدیر ارشد مجاز به مشاهده فهرست گیرندگان است';
  end if;

  return query
  select p.id,
         coalesce(nullif(trim(p.display_name),''),'بدون نام')::text,
         coalesce(p.phone,'')::text,
         coalesce(p.username,'')::text,
         coalesce(p.is_suspended,false),
         case when exists (
           select 1 from public.user_roles ur
           where ur.user_id=p.id and ur.role in ('admin','super_admin')
         ) then 'managers' else 'members' end::text
  from public.profiles p
  order by
    case when exists (
      select 1 from public.user_roles ur
      where ur.user_id=p.id and ur.role in ('admin','super_admin')
    ) then 0 else 1 end,
    coalesce(nullif(trim(p.display_name),''),'بدون نام'),
    p.created_at desc;
end;
$$;

create or replace function public.send_admin_notification(
  p_user_ids uuid[],
  p_title text,
  p_body text,
  p_link_url text default null
)
returns integer
language plpgsql
security definer
set search_path=public
as $$
declare inserted_count integer;
begin
  if not exists (
    select 1 from public.user_roles
    where user_id=auth.uid() and role='super_admin'
  ) then
    raise exception 'فقط مدیر ارشد مجاز به ارسال اعلان است';
  end if;

  if p_title is null or length(trim(p_title)) not between 1 and 120 then
    raise exception 'عنوان اعلان باید بین ۱ تا ۱۲۰ نویسه باشد';
  end if;
  if p_body is null or length(trim(p_body)) not between 1 and 4000 then
    raise exception 'متن اعلان باید بین ۱ تا ۴۰۰۰ نویسه باشد';
  end if;
  if coalesce(cardinality(p_user_ids),0)=0 then
    raise exception 'حداقل یک گیرنده انتخاب کنید';
  end if;

  insert into public.admin_notifications(user_id,sender_id,title,body,link_url)
  select distinct p.id,auth.uid(),trim(p_title),trim(p_body),nullif(trim(p_link_url),'')
  from public.profiles p
  where p.id=any(p_user_ids);

  get diagnostics inserted_count = row_count;
  if inserted_count=0 then
    raise exception 'هیچ‌یک از گیرندگان انتخاب‌شده معتبر نیستند';
  end if;
  return inserted_count;
end;
$$;

revoke all on function public.admin_list_notification_recipients() from public;
revoke all on function public.send_admin_notification(uuid[],text,text,text) from public;
grant execute on function public.admin_list_notification_recipients() to authenticated;
grant execute on function public.send_admin_notification(uuid[],text,text,text) to authenticated;

commit;
