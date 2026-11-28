-- Fix UUID type mismatch when redeeming or rejecting loyalty rewards.
-- Existing function signatures and access-control grants are preserved.
begin;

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

  perform 1 from public.profiles where id=v_user for update;
  select * into r from public.rewards
  where id=p_reward_id and is_active
    and (starts_at is null or starts_at <= now())
    and (ends_at is null or ends_at > now())
  for update;
  if not found then raise exception 'این جایزه در حال حاضر فعال نیست'; end if;

  select coalesce(sum(points_delta),0)::bigint into v_balance
  from public.points_transactions
  where user_id=v_user and points_bucket in ('both','spendable');
  if v_balance < r.points_cost then raise exception 'امتیاز قابل‌خرج کافی نیست'; end if;

  if r.stock_quantity is not null and r.stock_quantity < 1 then
    raise exception 'موجودی این جایزه تمام شده است';
  end if;

  if r.per_user_limit is not null then
    select count(*) into v_used from public.reward_redemptions
    where user_id=v_user and reward_id=r.id and status <> 'rejected';
    if v_used >= r.per_user_limit then raise exception 'محدودیت دریافت این جایزه برای شما تکمیل شده است'; end if;
  end if;

  insert into public.reward_redemptions(user_id,reward_id,points_cost,status)
  values(v_user,r.id,r.points_cost,case when r.requires_approval then 'pending' else 'approved' end)
  returning * into v_redemption;

  insert into public.points_transactions(
    user_id,points_delta,reason_code,description,reference_type,reference_id,
    idempotency_key,points_bucket
  ) values (
    v_user,-r.points_cost,'reward_redemption','مصرف امتیاز برای: '||r.title,
    'reward_redemption',v_redemption.id,
    'reward-redemption:'||v_redemption.id::text,'spendable'
  );

  if r.stock_quantity is not null then
    update public.rewards set stock_quantity=stock_quantity-1,updated_at=now()
    where id=r.id;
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
begin
  if not (public.is_super_admin() or public.has_permission('store.manage','update')) then
    raise exception 'دسترسی ندارید';
  end if;

  select * into v_redemption from public.reward_redemptions
  where id=p_redemption_id and status='pending' for update;
  if not found then raise exception 'درخواست در وضعیت قابل بررسی نیست'; end if;

  select * into v_reward from public.rewards where id=v_redemption.reward_id for update;
  if p_approve then
    update public.reward_redemptions
    set status='approved',admin_note=p_admin_note,reviewed_by=auth.uid(),reviewed_at=now()
    where id=v_redemption.id returning * into v_redemption;
  else
    insert into public.points_transactions(
      user_id,points_delta,reason_code,description,reference_type,reference_id,
      idempotency_key,points_bucket
    ) values (
      v_redemption.user_id,v_redemption.points_cost,'reward_refund',
      'بازگشت امتیاز بابت رد درخواست جایزه','reward_redemption',v_redemption.id,
      'reward-refund:'||v_redemption.id::text,'spendable'
    ) on conflict(idempotency_key) do nothing;

    if v_reward.stock_quantity is not null then
      update public.rewards set stock_quantity=stock_quantity+1,updated_at=now()
      where id=v_reward.id;
    end if;
    update public.reward_redemptions
    set status='rejected',admin_note=p_admin_note,reviewed_by=auth.uid(),reviewed_at=now()
    where id=v_redemption.id returning * into v_redemption;
  end if;
  return v_redemption;
end;
$$;

commit;
