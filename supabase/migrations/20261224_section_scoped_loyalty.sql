-- Section-scoped points and services for Simorgh modules.
-- Existing global records remain available to the legacy global admin screen.
alter table public.point_rules
  add column if not exists module_key text not null default 'general';
alter table public.rewards
  add column if not exists module_key text not null default 'general';
alter table public.member_point_activity_requests
  add column if not exists module_key text not null default 'general';

update public.member_point_activity_requests r
set module_key = coalesce(pr.module_key, 'general')
from public.point_rules pr
where pr.id::text = r.rule_id
  and r.module_key = 'general';

create index if not exists point_rules_module_active_idx
  on public.point_rules(module_key, is_active, title);
create index if not exists rewards_module_active_idx
  on public.rewards(module_key, is_active, points_cost);
create index if not exists member_point_activity_requests_module_status_idx
  on public.member_point_activity_requests(module_key, status, created_at desc);

create or replace function public.can_manage_simorgh_module(p_module_key text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select auth.uid() is not null and (
    exists (
      select 1 from public.user_roles ur
      where ur.user_id = auth.uid() and ur.role = 'super_admin'
    )
    or exists (
      select 1 from public.admin_permissions ap
      where ap.user_id = auth.uid()
        and ap.permission_key = case p_module_key
          when 'library' then 'library.manage'
          when 'forum' then 'forum.moderate'
          when 'events' then 'events.manage'
          when 'cafe' then 'cafe.manage'
          when 'store' then 'store.manage'
          else null
        end
        and ap.can_view = true
        and ap.can_update = true
    )
  );
$$;

grant execute on function public.can_manage_simorgh_module(text) to authenticated;

drop policy if exists member_point_activity_requests_module_admin_read on public.member_point_activity_requests;
create policy member_point_activity_requests_module_admin_read
  on public.member_point_activity_requests for select to authenticated
  using (public.can_manage_simorgh_module(module_key));

create or replace function public.submit_point_activity_request(
  p_rule_id text,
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
  v_module_key text;
  v_request_id uuid;
begin
  if v_user_id is null then
    raise exception 'برای ثبت درخواست ابتدا وارد حساب شوید';
  end if;

  select id::text, title, points, module_key
    into v_rule_id, v_title, v_points, v_module_key
  from public.point_rules
  where id::text = p_rule_id and is_active = true;

  if not found then
    raise exception 'این فعالیت امتیازآور فعال نیست';
  end if;

  insert into public.member_point_activity_requests
    (user_id, rule_id, activity_title, points, member_note, module_key)
  values
    (v_user_id, v_rule_id, v_title, v_points,
     nullif(trim(coalesce(p_member_note, '')), ''), coalesce(v_module_key, 'general'))
  returning id into v_request_id;

  return v_request_id;
end;
$$;

create or replace function public.review_point_activity_request(
  p_request_id uuid,
  p_approve boolean,
  p_admin_note text default null
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_request public.member_point_activity_requests%rowtype;
begin
  select * into v_request
  from public.member_point_activity_requests
  where id = p_request_id
  for update;

  if not found then
    raise exception 'درخواست پیدا نشد';
  end if;
  if not public.can_manage_simorgh_module(v_request.module_key) then
    raise exception 'برای مدیریت امتیازهای این بخش دسترسی ندارید';
  end if;
  if v_request.status <> 'pending' then
    raise exception 'این درخواست قبلاً بررسی شده است';
  end if;

  if p_approve then
    perform public.admin_award_points(
      v_request.user_id,
      v_request.points,
      'spendable',
      'فعالیت تأییدشده: ' || v_request.activity_title,
      'activity-request:' || v_request.id::text
    );
  end if;

  update public.member_point_activity_requests
  set status = case when p_approve then 'approved' else 'rejected' end,
      admin_note = nullif(trim(coalesce(p_admin_note, '')), ''),
      reviewed_by = auth.uid(),
      reviewed_at = now()
  where id = p_request_id;
end;
$$;

create or replace function public.save_module_point_rule(
  p_module_key text,
  p_id text default null,
  p_title text default null,
  p_points integer default null,
  p_is_active boolean default true,
  p_requires_approval boolean default true
)
returns text
language plpgsql
security definer
set search_path = public
as $$
declare
  v_id text;
begin
  if p_module_key not in ('library','forum','events','cafe','store') then
    raise exception 'بخش نامعتبر است';
  end if;
  if p_id is null then
    if not exists (
      select 1 from public.admin_permissions ap
      where ap.user_id = auth.uid()
        and ap.permission_key = case p_module_key
          when 'library' then 'library.manage' when 'forum' then 'forum.moderate'
          when 'events' then 'events.manage' when 'cafe' then 'cafe.manage'
          when 'store' then 'store.manage' end
        and ap.can_view and ap.can_create
    ) and not exists (select 1 from public.user_roles ur where ur.user_id=auth.uid() and ur.role='super_admin') then
      raise exception 'دسترسی ایجاد فعالیت در این بخش را ندارید';
    end if;
  elsif not public.can_manage_simorgh_module(p_module_key) then
    raise exception 'دسترسی ویرایش فعالیت‌های این بخش را ندارید';
  end if;
  if coalesce(trim(p_title),'') = '' or p_points is null or p_points < 1 then
    raise exception 'عنوان و مقدار امتیاز باید معتبر باشد';
  end if;

  if p_id is null then
    v_id := gen_random_uuid()::text;
    insert into public.point_rules(id,title,points,is_active,requires_approval,module_key,updated_at)
    values(v_id,trim(p_title),p_points,coalesce(p_is_active,true),coalesce(p_requires_approval,true),p_module_key,now());
  else
    update public.point_rules
    set title=trim(p_title),points=p_points,is_active=coalesce(p_is_active,true),
        requires_approval=coalesce(p_requires_approval,true),module_key=p_module_key,updated_at=now()
    where id::text=p_id;
    if not found then raise exception 'فعالیت پیدا نشد'; end if;
    v_id := p_id;
  end if;
  return v_id;
end;
$$;

create or replace function public.save_module_reward(
  p_module_key text,
  p_id uuid default null,
  p_title text default null,
  p_description text default null,
  p_points_cost integer default null,
  p_stock_quantity integer default null,
  p_requires_approval boolean default true,
  p_is_active boolean default true
)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  v_id uuid;
begin
  if p_module_key not in ('library','forum','events','cafe','store') then
    raise exception 'بخش نامعتبر است';
  end if;
  if p_id is null then
    if not exists (
      select 1 from public.admin_permissions ap
      where ap.user_id = auth.uid()
        and ap.permission_key = case p_module_key
          when 'library' then 'library.manage' when 'forum' then 'forum.moderate'
          when 'events' then 'events.manage' when 'cafe' then 'cafe.manage'
          when 'store' then 'store.manage' end
        and ap.can_view and ap.can_create
    ) and not exists (select 1 from public.user_roles ur where ur.user_id=auth.uid() and ur.role='super_admin') then
      raise exception 'دسترسی ایجاد خدمت در این بخش را ندارید';
    end if;
  elsif not public.can_manage_simorgh_module(p_module_key) then
    raise exception 'دسترسی ویرایش خدمات این بخش را ندارید';
  end if;
  if coalesce(trim(p_title),'') = '' or p_points_cost is null or p_points_cost < 1
     or (p_stock_quantity is not null and p_stock_quantity < 0) then
    raise exception 'عنوان، هزینه امتیازی یا موجودی معتبر نیست';
  end if;

  if p_id is null then
    insert into public.rewards(title,description,points_cost,stock_quantity,requires_approval,is_active,module_key)
    values(trim(p_title),nullif(trim(coalesce(p_description,'')),''),p_points_cost,p_stock_quantity,
           coalesce(p_requires_approval,true),coalesce(p_is_active,true),p_module_key)
    returning id into v_id;
  else
    update public.rewards
    set title=trim(p_title),description=nullif(trim(coalesce(p_description,'')),''),
        points_cost=p_points_cost,stock_quantity=p_stock_quantity,
        requires_approval=coalesce(p_requires_approval,true),is_active=coalesce(p_is_active,true),
        module_key=p_module_key,updated_at=now()
    where id=p_id
    returning id into v_id;
    if v_id is null then raise exception 'خدمت پیدا نشد'; end if;
  end if;
  return v_id;
end;
$$;

create or replace function public.review_module_loyalty_redemption(
  p_redemption_id uuid,
  p_approve boolean,
  p_admin_note text default null
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_module_key text;
begin
  select r.module_key into v_module_key
  from public.reward_redemptions rr
  join public.rewards r on r.id=rr.reward_id
  where rr.id=p_redemption_id
  for update of rr;

  if v_module_key is null then raise exception 'درخواست خدمت پیدا نشد'; end if;
  if not public.can_manage_simorgh_module(v_module_key) then
    raise exception 'برای مدیریت خدمات این بخش دسترسی ندارید';
  end if;

  execute 'select public.review_loyalty_redemption($1,$2,$3)'
    using p_redemption_id,p_approve,p_admin_note;
end;
$$;

grant execute on function public.submit_point_activity_request(text,text) to authenticated;
grant execute on function public.review_point_activity_request(uuid,boolean,text) to authenticated;
grant execute on function public.save_module_point_rule(text,text,text,integer,boolean,boolean) to authenticated;
grant execute on function public.save_module_reward(text,uuid,text,text,integer,integer,boolean,boolean) to authenticated;
grant execute on function public.review_module_loyalty_redemption(uuid,boolean,text) to authenticated;
