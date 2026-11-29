-- 013: Separate membership XP from spendable credits.
-- Historical 'both' transactions remain membership-only.
-- Existing positive spendable rows without expiry are expired at their creation
-- timestamp so legacy unbacked refunds cannot create new spendable balance.

begin;

alter table public.points_transactions
  add column if not exists expires_at timestamptz;

update public.points_transactions
set expires_at = created_at
where points_bucket = 'spendable'
  and points_delta > 0
  and expires_at is null;

create index if not exists idx_points_transactions_spendable_expiry
  on public.points_transactions (user_id, expires_at, created_at)
  where points_bucket = 'spendable' and points_delta > 0;

create table if not exists public.point_transaction_allocations (
  id uuid primary key default gen_random_uuid(),
  debit_transaction_id uuid not null references public.points_transactions(id) on delete restrict,
  credit_transaction_id uuid not null references public.points_transactions(id) on delete restrict,
  allocated_points integer not null check (allocated_points > 0),
  created_at timestamptz not null default now(),
  constraint uq_point_allocation_debit_credit unique (debit_transaction_id, credit_transaction_id)
);

create index if not exists idx_point_allocations_credit
  on public.point_transaction_allocations (credit_transaction_id);

create table if not exists public.point_transaction_refunds (
  id uuid primary key default gen_random_uuid(),
  allocation_id uuid not null unique references public.point_transaction_allocations(id) on delete restrict,
  refund_transaction_id uuid not null unique references public.points_transactions(id) on delete restrict,
  points_amount integer not null check (points_amount > 0),
  created_at timestamptz not null default now()
);

alter table public.point_transaction_allocations enable row level security;
alter table public.point_transaction_refunds enable row level security;

drop policy if exists point_allocations_admin_read on public.point_transaction_allocations;
create policy point_allocations_admin_read on public.point_transaction_allocations
for select to authenticated
using (public.is_super_admin() or public.has_permission('users.manage','view'));

drop policy if exists point_refunds_admin_read on public.point_transaction_refunds;
create policy point_refunds_admin_read on public.point_transaction_refunds
for select to authenticated
using (public.is_super_admin() or public.has_permission('users.manage','view'));

revoke all on public.point_transaction_allocations from anon, authenticated;
revoke all on public.point_transaction_refunds from anon, authenticated;
grant select on public.point_transaction_allocations to authenticated;
grant select on public.point_transaction_refunds to authenticated;

create or replace function public.set_spendable_expiry()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if new.points_bucket = 'spendable' and new.points_delta > 0 and new.expires_at is null then
    new.expires_at := coalesce(new.created_at, now()) + interval '12 months';
  end if;
  return new;
end;
$$;

drop trigger if exists points_set_spendable_expiry on public.points_transactions;
create trigger points_set_spendable_expiry
before insert on public.points_transactions
for each row execute function public.set_spendable_expiry();

create or replace function public.allocate_spendable_debit()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_credit record;
  v_remaining integer;
  v_available bigint;
  v_take integer;
begin
  if new.points_bucket <> 'spendable' or new.points_delta >= 0 then
    return new;
  end if;

  -- Serialize all spendable debits for this member, including concurrent RPCs.
  perform 1 from public.profiles where id = new.user_id for update;
  if not found then
    raise exception 'پروفایل عضو برای تخصیص اعتبار پیدا نشد';
  end if;

  select coalesce(sum(t.points_delta - coalesce(a.allocated, 0)), 0)
    into v_available
  from public.points_transactions t
  left join lateral (
    select sum(x.allocated_points)::bigint as allocated
    from public.point_transaction_allocations x
    where x.credit_transaction_id = t.id
  ) a on true
  where t.user_id = new.user_id
    and t.points_bucket = 'spendable'
    and t.points_delta > 0
    and t.expires_at > now();

  v_remaining := -new.points_delta;
  if v_available < v_remaining then
    raise exception 'اعتبار قابل‌مصرف معتبر و کافی نیست';
  end if;

  for v_credit in
    select t.id, t.points_delta, t.expires_at, t.created_at,
      coalesce((
        select sum(x.allocated_points)::integer
        from public.point_transaction_allocations x
        where x.credit_transaction_id = t.id
      ), 0) as allocated
    from public.points_transactions t
    where t.user_id = new.user_id
      and t.points_bucket = 'spendable'
      and t.points_delta > 0
      and t.expires_at > now()
    order by t.expires_at asc, t.created_at asc, t.id
    for update
  loop
    exit when v_remaining <= 0;
    v_take := least(v_remaining, v_credit.points_delta - v_credit.allocated);
    if v_take > 0 then
      insert into public.point_transaction_allocations(
        debit_transaction_id, credit_transaction_id, allocated_points
      ) values (new.id, v_credit.id, v_take);
      v_remaining := v_remaining - v_take;
    end if;
  end loop;

  if v_remaining <> 0 then
    raise exception 'تخصیص اعتبار کامل نشد؛ عملیات لغو شد';
  end if;

  return new;
end;
$$;

drop trigger if exists points_allocate_spendable_debit on public.points_transactions;
create trigger points_allocate_spendable_debit
after insert on public.points_transactions
for each row
when (new.points_bucket = 'spendable' and new.points_delta < 0)
execute function public.allocate_spendable_debit();

create or replace view public.user_loyalty_balance as
select
  p.id as user_id,
  coalesce((
    select sum(t.points_delta)
    from public.points_transactions t
    where t.user_id = p.id
      and t.points_bucket in ('both','membership')
  ), 0)::bigint as membership_points,
  coalesce((
    select sum(t.points_delta - coalesce(a.allocated, 0))
    from public.points_transactions t
    left join lateral (
      select sum(x.allocated_points)::bigint as allocated
      from public.point_transaction_allocations x
      where x.credit_transaction_id = t.id
    ) a on true
    where t.user_id = p.id
      and t.points_bucket = 'spendable'
      and t.points_delta > 0
      and t.expires_at > now()
  ), 0)::bigint as spendable_points
from public.profiles p;

create or replace function public.redeem_loyalty_reward(p_reward_id uuid)
returns public.reward_redemptions
language plpgsql
security definer
set search_path = public
as $$
declare
  v_user uuid := auth.uid();
  r public.rewards%rowtype;
  v_balance bigint;
  v_used integer;
  v_redemption public.reward_redemptions%rowtype;
begin
  if v_user is null then raise exception 'ابتدا وارد حساب شوید'; end if;

  perform 1 from public.profiles where id = v_user for update;
  if not found then raise exception 'پروفایل کاربر پیدا نشد'; end if;

  select coalesce(spendable_points, 0) into v_balance
  from public.user_loyalty_balance where user_id = v_user;

  select * into r from public.rewards
  where id = p_reward_id and is_active
    and (starts_at is null or starts_at <= now())
    and (ends_at is null or ends_at > now())
  for update;
  if not found then raise exception 'این جایزه در حال حاضر فعال نیست'; end if;

  if v_balance < r.points_cost then raise exception 'اعتبار قابل‌مصرف کافی نیست'; end if;
  if r.stock_quantity is not null and r.stock_quantity < 1 then
    raise exception 'موجودی این جایزه تمام شده است';
  end if;

  if r.per_user_limit is not null then
    select count(*) into v_used from public.reward_redemptions
    where user_id = v_user and reward_id = r.id and status <> 'rejected';
    if v_used >= r.per_user_limit then raise exception 'محدودیت دریافت این جایزه برای شما تکمیل شده است'; end if;
  end if;

  insert into public.reward_redemptions(user_id, reward_id, points_cost, status)
  values(v_user, r.id, r.points_cost, case when r.requires_approval then 'pending' else 'approved' end)
  returning * into v_redemption;

  insert into public.points_transactions(
    user_id, points_delta, reason_code, description, reference_type, reference_id,
    idempotency_key, points_bucket
  ) values (
    v_user, -r.points_cost, 'reward_redemption', 'مصرف اعتبار برای: ' || r.title,
    'reward_redemption', v_redemption.id,
    'reward-redemption:' || v_redemption.id::text, 'spendable'
  );

  if r.stock_quantity is not null then
    update public.rewards set stock_quantity = stock_quantity - 1, updated_at = now()
    where id = r.id;
  end if;
  return v_redemption;
end;
$$;

create or replace function public.review_loyalty_redemption(
  p_redemption_id uuid,
  p_approve boolean,
  p_admin_note text default null
)
returns public.reward_redemptions
language plpgsql
security definer
set search_path = public
as $$
declare
  v_redemption public.reward_redemptions%rowtype;
  v_reward public.rewards%rowtype;
  v_allocation record;
  v_refund_id uuid;
  v_refund_key text;
begin
  if not (public.is_super_admin() or public.has_permission('store.manage','update')) then
    raise exception 'دسترسی ندارید';
  end if;

  select * into v_redemption from public.reward_redemptions
  where id = p_redemption_id and status = 'pending' for update;
  if not found then raise exception 'درخواست در وضعیت قابل بررسی نیست'; end if;

  select * into v_reward from public.rewards where id = v_redemption.reward_id for update;

  if p_approve then
    update public.reward_redemptions
    set status = 'approved', admin_note = p_admin_note,
        reviewed_by = auth.uid(), reviewed_at = now()
    where id = v_redemption.id returning * into v_redemption;
  else
    -- Refund each original allocation separately, preserving that grant's expiry.
    for v_allocation in
      select a.id as allocation_id, a.allocated_points,
             credit.expires_at
      from public.point_transaction_allocations a
      join public.points_transactions credit on credit.id = a.credit_transaction_id
      where a.debit_transaction_id = (
        select id from public.points_transactions
        where idempotency_key = 'reward-redemption:' || v_redemption.id::text
      )
      order by a.id
    loop
      v_refund_key := 'reward-refund:' || v_redemption.id::text || ':' || v_allocation.allocation_id::text;

      insert into public.points_transactions(
        user_id, points_delta, reason_code, description, reference_type,
        reference_id, idempotency_key, points_bucket, expires_at
      ) values (
        v_redemption.user_id, v_allocation.allocated_points, 'reward_refund',
        'بازگشت اعتبار بابت رد درخواست جایزه', 'reward_redemption',
        v_redemption.id, v_refund_key, 'spendable', v_allocation.expires_at
      )
      on conflict (idempotency_key) do nothing
      returning id into v_refund_id;

      if v_refund_id is null then
        select id into v_refund_id from public.points_transactions
        where idempotency_key = v_refund_key;
      end if;

      insert into public.point_transaction_refunds(allocation_id, refund_transaction_id, points_amount)
      values(v_allocation.allocation_id, v_refund_id, v_allocation.allocated_points)
      on conflict (allocation_id) do nothing;
    end loop;

    if v_reward.stock_quantity is not null then
      update public.rewards set stock_quantity = stock_quantity + 1, updated_at = now()
      where id = v_reward.id;
    end if;

    update public.reward_redemptions
    set status = 'rejected', admin_note = p_admin_note,
        reviewed_by = auth.uid(), reviewed_at = now()
    where id = v_redemption.id returning * into v_redemption;
  end if;
  return v_redemption;
end;
$$;

create or replace function public.admin_confirm_penalty_case(
  p_case_id uuid,
  p_admin_message text default null
)
returns uuid
language plpgsql
security definer
set search_path = public, auth
as $$
declare
  v_case public.penalty_cases%rowtype;
  v_settlement public.penalty_settlements%rowtype;
  v_available bigint;
  v_key text;
begin
  if not (public.is_super_admin() or public.has_permission('library.manage','update')) then
    raise exception 'دسترسی مدیریت پرونده‌های کتابخانه ندارید';
  end if;

  select * into v_case from public.penalty_cases where id = p_case_id for update;
  if not found then raise exception 'پرونده پیدا نشد'; end if;
  if v_case.status <> 'pending_confirmation' then
    raise exception 'این پرونده در انتظار تأیید نهایی نیست';
  end if;

  perform 1 from public.profiles where id = v_case.user_id for update;
  if not found then raise exception 'پروفایل عضو پیدا نشد'; end if;

  if not exists (
    select 1 from public.penalty_settlements
    where penalty_case_id = p_case_id and status = 'pending'
  ) then
    raise exception 'روش تسویه‌ای برای تأیید وجود ندارد';
  end if;

  for v_settlement in
    select * from public.penalty_settlements
    where penalty_case_id = p_case_id and status = 'pending'
    order by created_at, id
    for update
  loop
    if v_settlement.settlement_type = 'membership_deduction' then
      if coalesce(v_settlement.points_amount, 0) <= 0 then
        raise exception 'مقدار کسر امتیاز عضویت معتبر نیست';
      end if;
      select coalesce(sum(points_delta), 0) into v_available
      from public.points_transactions
      where user_id = v_case.user_id and points_bucket in ('both','membership');
      if v_available < v_settlement.points_amount then
        raise exception 'امتیاز عضویت عضو برای این کسر کافی نیست';
      end if;
      v_key := 'penalty:' || p_case_id::text || ':' || v_settlement.id::text;
      insert into public.points_transactions(
        user_id, points_delta, reason_code, description, reference_type,
        reference_id, idempotency_key, points_bucket
      ) values (
        v_case.user_id, -v_settlement.points_amount, 'penalty_membership_deduction',
        'کسر امتیاز عضویت طبق تصمیم پرونده دیرکرد', 'penalty_case',
        p_case_id, v_key, 'membership'
      ) on conflict (idempotency_key) do nothing;

    elsif v_settlement.settlement_type = 'spendable_deduction' then
      if coalesce(v_settlement.points_amount, 0) <= 0 then
        raise exception 'مقدار کسر اعتبار قابل‌مصرف معتبر نیست';
      end if;
      select coalesce(spendable_points, 0) into v_available
      from public.user_loyalty_balance where user_id = v_case.user_id;
      if v_available < v_settlement.points_amount then
        raise exception 'اعتبار قابل‌مصرف عضو برای این کسر کافی نیست';
      end if;
      v_key := 'penalty:' || p_case_id::text || ':' || v_settlement.id::text;
      insert into public.points_transactions(
        user_id, points_delta, reason_code, description, reference_type,
        reference_id, idempotency_key, points_bucket
      ) values (
        v_case.user_id, -v_settlement.points_amount, 'penalty_spendable_deduction',
        'کسر اعتبار قابل‌مصرف طبق تصمیم پرونده دیرکرد', 'penalty_case',
        p_case_id, v_key, 'spendable'
      ) on conflict (idempotency_key) do nothing;
    end if;

    update public.penalty_settlements
    set status = 'completed', confirmed_by = auth.uid(), confirmed_at = now()
    where id = v_settlement.id;
  end loop;

  update public.penalty_cases
  set status = 'settled', settled_at = now(), updated_at = now(),
      admin_message = coalesce(nullif(p_admin_message, ''), admin_message)
  where id = p_case_id;

  insert into public.notifications(user_id, title, body, notification_type, reference_type, reference_id)
  values (
    v_case.user_id, 'پرونده دیرکرد تعیین تکلیف شد',
    coalesce(nullif(p_admin_message, ''), 'مدیر انجام تعهدات پرونده شما را تأیید کرد و پرونده بسته شد.'),
    'penalty_case', 'penalty_case', p_case_id
  );
  return p_case_id;
end;
$$;

create or replace function public.cancel_event_registration(p_registration_id uuid)
returns public.event_registrations
language plpgsql
security definer
set search_path = public
as $$
declare
  v_user uuid := auth.uid();
  r public.event_registrations%rowtype;
  e public.events%rowtype;
begin
  select * into r from public.event_registrations
  where id = p_registration_id for update;
  if not found or r.user_id <> v_user or r.status <> 'registered' then
    raise exception 'ثبت‌نام فعال پیدا نشد';
  end if;

  select * into e from public.events where id = r.event_id;
  if e.starts_at is not null and now() >= e.starts_at then
    raise exception 'قانون لغو پس از شروع رویداد هنوز تعیین نشده است';
  end if;

  -- Cancellation never deducts membership XP automatically.
  update public.event_registrations
  set status = 'cancelled', cancelled_at = now()
  where id = r.id returning * into r;
  return r;
end;
$$;

create or replace function public.mark_event_attendance(
  p_registration_person_id uuid,
  p_attendance_status text,
  p_notes text default null
)
returns public.event_attendance
language plpgsql
security definer
set search_path = public
as $$
declare
  v_registration public.event_registrations%rowtype;
  a public.event_attendance%rowtype;
begin
  if not (public.is_super_admin() or public.has_permission('events.manage','update')) then
    raise exception 'دسترسی ندارید';
  end if;
  if p_attendance_status not in ('present','absent','excused','pending') then
    raise exception 'وضعیت حضور نامعتبر است';
  end if;

  select r.* into v_registration
  from public.event_registration_people ep
  join public.event_registrations r on r.id = ep.registration_id
  where ep.id = p_registration_person_id;
  if v_registration.id is null then raise exception 'فرد ثبت‌نام‌شده پیدا نشد'; end if;

  insert into public.event_attendance(
    registration_person_id, attendance_status, marked_by, marked_at, notes, penalty_applied
  ) values (
    p_registration_person_id, p_attendance_status, auth.uid(), now(), p_notes, false
  )
  on conflict (registration_person_id) do update
    set attendance_status = excluded.attendance_status,
        marked_by = excluded.marked_by,
        marked_at = excluded.marked_at,
        notes = excluded.notes
  returning * into a;

  if p_attendance_status = 'present' and v_registration.attendance_points_snapshot > 0 then
    insert into public.points_transactions(
      user_id, points_delta, reason_code, description, reference_type,
      reference_id, idempotency_key, points_bucket
    ) values (
      v_registration.user_id, v_registration.attendance_points_snapshot,
      'event_attendance', 'امتیاز بابت حضور تأییدشده در رویداد',
      'event_registration', v_registration.id,
      'event-present:' || p_registration_person_id::text, 'membership'
    )
    on conflict (idempotency_key) do nothing;
  end if;

  -- Absence is recorded only; any penalty requires a separate manager decision.
  if p_attendance_status = 'absent' then
    insert into public.notifications(user_id, title, body, notification_type, reference_type, reference_id)
    values (
      v_registration.user_id, 'عدم حضور در رویداد',
      'عدم حضور شما در رویداد ثبت شد. در صورت نیاز، هرگونه تصمیم بعدی جداگانه به شما اعلام می‌شود.',
      'event_attendance', 'event_registration', v_registration.id
    );
  end if;

  return a;
end;
$$;

-- The return-book RPC must not be callable by anonymous users.
revoke all on function public.return_book(uuid) from anon;
grant execute on function public.return_book(uuid) to authenticated;

-- Keep existing RPC permissions and add the helper's internal-only posture.
revoke all on function public.set_spendable_expiry() from public, anon, authenticated;
revoke all on function public.allocate_spendable_debit() from public, anon, authenticated;

commit;
