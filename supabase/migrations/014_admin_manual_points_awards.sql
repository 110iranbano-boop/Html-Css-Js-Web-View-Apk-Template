begin;

-- Keep an explicit audit trail for manual awards made by administrators.
alter table public.points_transactions
  add column if not exists awarded_by_admin uuid references auth.users(id) on delete set null;

create or replace function public.admin_award_points(
  p_user_id uuid,
  p_points integer,
  p_bucket text,
  p_description text,
  p_idempotency_key text
)
returns public.points_transactions
language plpgsql
security definer
set search_path = public, auth
as $$
declare
  v_tx public.points_transactions%rowtype;
  v_reference_id uuid := gen_random_uuid();
  v_admin_id uuid := auth.uid();
  v_reason_code text;
begin
  if v_admin_id is null or not (
    public.is_super_admin()
    or public.has_permission('users.manage', 'update')
  ) then
    raise exception 'دسترسی اعطای امتیاز ندارید';
  end if;

  if p_user_id is null then
    raise exception 'عضو انتخاب‌شده معتبر نیست';
  end if;
  if p_points is null or p_points <= 0 then
    raise exception 'مقدار امتیاز باید عدد صحیح مثبت باشد';
  end if;
  if p_bucket is null or p_bucket not in ('membership', 'spendable') then
    raise exception 'نوع امتیاز معتبر نیست';
  end if;
  if nullif(trim(p_description), '') is null then
    raise exception 'شرح اعطای امتیاز الزامی است';
  end if;
  if nullif(trim(p_idempotency_key), '') is null then
    raise exception 'شناسه یکتای عملیات الزامی است';
  end if;

  perform 1 from public.profiles where id = p_user_id;
  if not found then
    raise exception 'پروفایل عضو پیدا نشد';
  end if;

  v_reason_code := case
    when p_bucket = 'membership' then 'admin_manual_membership'
    else 'admin_manual_spendable'
  end;

  insert into public.points_transactions (
    user_id,
    points_delta,
    reason_code,
    description,
    reference_type,
    reference_id,
    idempotency_key,
    points_bucket,
    awarded_by_admin,
    rule_code
  ) values (
    p_user_id,
    p_points,
    v_reason_code,
    trim(p_description),
    'admin_manual_award',
    v_reference_id,
    trim(p_idempotency_key),
    p_bucket,
    v_admin_id,
    null
  )
  on conflict (idempotency_key) do nothing
  returning * into v_tx;

  if v_tx.id is null then
    select * into v_tx
    from public.points_transactions
    where idempotency_key = trim(p_idempotency_key);

    if not found
      or v_tx.user_id <> p_user_id
      or v_tx.points_delta <> p_points
      or v_tx.points_bucket <> p_bucket
      or v_tx.description <> trim(p_description)
      or v_tx.awarded_by_admin is distinct from v_admin_id then
      raise exception 'شناسه یکتای عملیات قبلاً برای اطلاعات دیگری استفاده شده است';
    end if;
  end if;

  return v_tx;
end;
$$;

revoke all on function public.admin_award_points(uuid, integer, text, text, text)
  from public, anon;
grant execute on function public.admin_award_points(uuid, integer, text, text, text)
  to authenticated;

commit;
