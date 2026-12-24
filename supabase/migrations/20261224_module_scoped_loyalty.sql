-- Scope loyalty activities and services to their owning application module.
alter table public.point_rules
  add column if not exists module_key text not null default 'library';
alter table public.rewards
  add column if not exists module_key text not null default 'library';
alter table public.member_point_activity_requests
  add column if not exists module_key text not null default 'library';

update public.member_point_activity_requests
set module_key = 'library'
where module_key is null or module_key = '';

alter table public.point_rules drop constraint if exists point_rules_module_key_check;
alter table public.point_rules add constraint point_rules_module_key_check
  check (module_key in ('library','forum','events','cafe','art'));
alter table public.rewards drop constraint if exists rewards_module_key_check;
alter table public.rewards add constraint rewards_module_key_check
  check (module_key in ('library','forum','events','cafe','art'));
alter table public.member_point_activity_requests drop constraint if exists member_point_activity_requests_module_key_check;
alter table public.member_point_activity_requests add constraint member_point_activity_requests_module_key_check
  check (module_key in ('library','forum','events','cafe','art'));

create index if not exists point_rules_module_active_idx
  on public.point_rules(module_key,is_active);
create index if not exists rewards_module_active_idx
  on public.rewards(module_key,is_active);
create index if not exists member_point_activity_requests_module_status_idx
  on public.member_point_activity_requests(module_key,status,created_at desc);

create or replace function public.submit_module_point_activity_request(
  p_rule_id text,
  p_module_key text,
  p_member_note text default null
)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  v_user_id uuid := auth.uid();
  v_rule_id text;
  v_title text;
  v_points integer;
  v_request_id uuid;
begin
  if v_user_id is null then
    raise exception 'برای ثبت درخواست ابتدا وارد حساب شوید';
  end if;
  if p_module_key not in ('library','forum','events','cafe','art') then
    raise exception 'بخش انتخاب‌شده معتبر نیست';
  end if;

  select id::text,title,points
    into v_rule_id,v_title,v_points
  from public.point_rules
  where id::text=p_rule_id and module_key=p_module_key and is_active=true;

  if not found then
    raise exception 'این فعالیت در بخش انتخاب‌شده فعال نیست';
  end if;

  insert into public.member_point_activity_requests
    (user_id,rule_id,activity_title,points,member_note,module_key)
  values
    (v_user_id,v_rule_id,v_title,v_points,nullif(trim(coalesce(p_member_note,'')),''),p_module_key)
  returning id into v_request_id;

  return v_request_id;
end;
$$;

create or replace function public.review_module_point_activity_request(
  p_request_id uuid,
  p_approve boolean,
  p_module_key text,
  p_admin_note text default null
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_request public.member_point_activity_requests%rowtype;
  v_permission text;
  v_is_super boolean;
begin
  if p_module_key not in ('library','forum','events','cafe','art') then
    raise exception 'بخش انتخاب‌شده معتبر نیست';
  end if;

  v_permission := case p_module_key
    when 'library' then 'library.manage'
    when 'forum' then 'forum.moderate'
    when 'events' then 'events.manage'
    when 'cafe' then 'cafe.manage'
    when 'art' then 'store.manage'
  end;

  select exists(select 1 from public.user_roles
    where user_id=auth.uid() and role='super_admin') into v_is_super;
  if not v_is_super and not exists(
    select 1 from public.admin_permissions
    where user_id=auth.uid() and permission_key=v_permission
      and (can_view or can_update)
  ) then
    raise exception 'برای مدیریت امتیازهای این بخش مجوز ندارید';
  end if;

  select * into v_request
  from public.member_point_activity_requests
  where id=p_request_id and module_key=p_module_key
  for update;

  if not found then
    raise exception 'درخواست این بخش پیدا نشد';
  end if;
  if v_request.status <> 'pending' then
    raise exception 'این درخواست قبلاً بررسی شده است';
  end if;

  if p_approve then
    perform public.admin_award_points(
      v_request.user_id,
      v_request.points,
      'spendable',
      'فعالیت تأییدشده در بخش ' || p_module_key || ': ' || v_request.activity_title,
      'module-activity-request:' || v_request.id::text
    );
  end if;

  update public.member_point_activity_requests
  set status=case when p_approve then 'approved' else 'rejected' end,
      admin_note=nullif(trim(coalesce(p_admin_note,'')),''),
      reviewed_by=auth.uid(),
      reviewed_at=now()
  where id=p_request_id;
end;
$$;

grant execute on function public.submit_module_point_activity_request(text,text,text) to authenticated;
grant execute on function public.review_module_point_activity_request(uuid,boolean,text,text) to authenticated;


-- Section-level authorization for managers who have module permissions.
create or replace function public.can_manage_loyalty_module(p_module_key text,p_action text default 'view')
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select
    exists(select 1 from public.user_roles
      where user_id=auth.uid() and role='super_admin')
    or exists(
      select 1 from public.admin_permissions ap
      where ap.user_id=auth.uid()
        and ap.permission_key=case p_module_key
          when 'library' then 'library.manage'
          when 'forum' then 'forum.moderate'
          when 'events' then 'events.manage'
          when 'cafe' then 'cafe.manage'
          when 'art' then 'store.manage'
          else ''
        end
        and case p_action
          when 'create' then ap.can_create
          when 'update' then ap.can_update
          else ap.can_view
        end
    );
$$;

alter table public.point_rules enable row level security;
alter table public.rewards enable row level security;

drop policy if exists point_rules_module_manager_read on public.point_rules;
create policy point_rules_module_manager_read on public.point_rules
  for select to authenticated
  using (public.can_manage_loyalty_module(module_key,'view'));

drop policy if exists point_rules_module_manager_insert on public.point_rules;
create policy point_rules_module_manager_insert on public.point_rules
  for insert to authenticated
  with check (public.can_manage_loyalty_module(module_key,'create'));

drop policy if exists point_rules_module_manager_update on public.point_rules;
create policy point_rules_module_manager_update on public.point_rules
  for update to authenticated
  using (public.can_manage_loyalty_module(module_key,'update'))
  with check (public.can_manage_loyalty_module(module_key,'update'));

drop policy if exists rewards_module_manager_read on public.rewards;
create policy rewards_module_manager_read on public.rewards
  for select to authenticated
  using (public.can_manage_loyalty_module(module_key,'view'));

drop policy if exists rewards_module_manager_insert on public.rewards;
create policy rewards_module_manager_insert on public.rewards
  for insert to authenticated
  with check (public.can_manage_loyalty_module(module_key,'create'));

drop policy if exists rewards_module_manager_update on public.rewards;
create policy rewards_module_manager_update on public.rewards
  for update to authenticated
  using (public.can_manage_loyalty_module(module_key,'update'))
  with check (public.can_manage_loyalty_module(module_key,'update'));

drop policy if exists member_point_activity_requests_module_manager_read on public.member_point_activity_requests;
create policy member_point_activity_requests_module_manager_read
  on public.member_point_activity_requests for select to authenticated
  using (public.can_manage_loyalty_module(module_key,'view'));


drop policy if exists reward_redemptions_module_manager_read on public.reward_redemptions;
create policy reward_redemptions_module_manager_read on public.reward_redemptions
  for select to authenticated
  using (exists(
    select 1 from public.rewards r
    where r.id=reward_redemptions.reward_id
      and public.can_manage_loyalty_module(r.module_key,'view')
  ));

create or replace function public.review_module_loyalty_redemption(
  p_redemption_id uuid,
  p_approve boolean,
  p_module_key text,
  p_admin_note text default null
)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public.can_manage_loyalty_module(p_module_key,'update') then
    raise exception 'برای مدیریت خدمات این بخش مجوز ندارید';
  end if;
  if not exists(
    select 1 from public.reward_redemptions rr
    join public.rewards r on r.id=rr.reward_id
    where rr.id=p_redemption_id and r.module_key=p_module_key
  ) then
    raise exception 'درخواست خدمت این بخش پیدا نشد';
  end if;
  perform public.review_loyalty_redemption(p_redemption_id,p_approve,p_admin_note);
end;
$$;

create or replace function public.deliver_module_loyalty_redemption(
  p_redemption_id uuid,
  p_module_key text
)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public.can_manage_loyalty_module(p_module_key,'update') then
    raise exception 'برای ثبت تحویل خدمات این بخش مجوز ندارید';
  end if;
  if not exists(
    select 1 from public.reward_redemptions rr
    join public.rewards r on r.id=rr.reward_id
    where rr.id=p_redemption_id and r.module_key=p_module_key
  ) then
    raise exception 'درخواست خدمت این بخش پیدا نشد';
  end if;
  perform public.mark_loyalty_reward_delivered(p_redemption_id);
end;
$$;

grant execute on function public.review_module_loyalty_redemption(uuid,boolean,text,text) to authenticated;
grant execute on function public.deliver_module_loyalty_redemption(uuid,text) to authenticated;
