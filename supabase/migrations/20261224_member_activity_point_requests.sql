-- Member-submitted activity claims. Approval awards spendable points exactly once.
create table if not exists public.member_point_activity_requests (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  rule_id text not null,
  activity_title text not null,
  points integer not null check (points > 0),
  member_note text,
  status text not null default 'pending' check (status in ('pending','approved','rejected')),
  admin_note text,
  reviewed_by uuid references auth.users(id),
  reviewed_at timestamptz,
  created_at timestamptz not null default now()
);

create index if not exists member_point_activity_requests_user_created_idx
  on public.member_point_activity_requests(user_id, created_at desc);
create index if not exists member_point_activity_requests_status_created_idx
  on public.member_point_activity_requests(status, created_at asc);

alter table public.member_point_activity_requests enable row level security;

drop policy if exists member_point_activity_requests_owner_read on public.member_point_activity_requests;
create policy member_point_activity_requests_owner_read
  on public.member_point_activity_requests for select to authenticated
  using (user_id = auth.uid());

drop policy if exists member_point_activity_requests_admin_read on public.member_point_activity_requests;
create policy member_point_activity_requests_admin_read
  on public.member_point_activity_requests for select to authenticated
  using (public.is_simorgh_admin());

grant select on public.member_point_activity_requests to authenticated;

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
  v_request_id uuid;
begin
  if v_user_id is null then
    raise exception 'برای ثبت درخواست ابتدا وارد حساب شوید';
  end if;

  select id::text, title, points
    into v_rule_id, v_title, v_points
  from public.point_rules
  where id::text = p_rule_id and is_active = true;

  if not found then
    raise exception 'این فعالیت امتیازآور فعال نیست';
  end if;

  insert into public.member_point_activity_requests
    (user_id, rule_id, activity_title, points, member_note)
  values
    (v_user_id, v_rule_id, v_title, v_points, nullif(trim(coalesce(p_member_note, '')), ''))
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
  if not public.is_simorgh_admin() then
    raise exception 'دسترسی مدیر لازم است';
  end if;

  select * into v_request
  from public.member_point_activity_requests
  where id = p_request_id
  for update;

  if not found then
    raise exception 'درخواست پیدا نشد';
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

grant execute on function public.submit_point_activity_request(text, text) to authenticated;
grant execute on function public.review_point_activity_request(uuid, boolean, text) to authenticated;
