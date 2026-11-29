-- Penalty case workflow: manager decision, member response, manager confirmation.
begin;

create or replace function public.admin_decide_penalty_case(
  p_case_id uuid,
  p_admin_decision text,
  p_admin_message text,
  p_due_at timestamptz,
  p_settlements jsonb
)
returns uuid
language plpgsql
security definer
set search_path = public, auth
as $$
declare
  v_case public.penalty_cases%rowtype;
  v_item jsonb;
  v_count integer := 0;
begin
  if not (public.is_super_admin() or public.has_permission('library.manage','update')) then
    raise exception 'دسترسی مدیریت پرونده‌های کتابخانه ندارید';
  end if;
  if coalesce(jsonb_typeof(p_settlements),'') <> 'array'
     or jsonb_array_length(coalesce(p_settlements,'[]'::jsonb)) = 0 then
    raise exception 'حداقل یک روش تسویه باید انتخاب شود';
  end if;

  select * into v_case from public.penalty_cases where id=p_case_id for update;
  if not found then raise exception 'پرونده پیدا نشد'; end if;
  if v_case.status <> 'pending_review' then
    raise exception 'این پرونده در وضعیت قابل تصمیم‌گیری نیست';
  end if;

  for v_item in select value from jsonb_array_elements(p_settlements)
  loop
    if coalesce(v_item->>'settlement_type','') not in
      ('cash','compensatory_activity','damage_compensation','membership_deduction','spendable_deduction','other') then
      raise exception 'روش تسویه نامعتبر است';
    end if;
    if v_item->>'settlement_type' in ('membership_deduction','spendable_deduction')
       and coalesce(nullif(v_item->>'points_amount','')::integer,0) <= 0 then
      raise exception 'مقدار کسر امتیاز باید بیشتر از صفر باشد';
    end if;
    if v_item->>'settlement_type'='cash'
       and coalesce(nullif(v_item->>'amount','')::numeric,0) <= 0 then
      raise exception 'برای پرداخت نقدی، مبلغ معتبر وارد کنید';
    end if;
    if nullif(v_item->>'amount','') is not null
       and (v_item->>'amount')::numeric < 0 then
      raise exception 'مبلغ نمی‌تواند منفی باشد';
    end if;
    if nullif(v_item->>'points_amount','') is not null
       and (v_item->>'points_amount')::integer < 0 then
      raise exception 'مقدار امتیاز نمی‌تواند منفی باشد';
    end if;
    if v_item->>'settlement_type'='other'
       and nullif(trim(coalesce(v_item->>'description','')),'') is null then
      raise exception 'برای روش دیگر، شرح آن را وارد کنید';
    end if;
    insert into public.penalty_settlements(
      penalty_case_id,settlement_type,amount,points_amount,description,status,created_by
    ) values (
      p_case_id,
      v_item->>'settlement_type',
      nullif(v_item->>'amount','')::numeric,
      nullif(v_item->>'points_amount','')::integer,
      nullif(v_item->>'description',''),
      'pending',
      auth.uid()
    );
    v_count := v_count + 1;
  end loop;

  update public.penalty_cases
  set status='awaiting_member',
      admin_decision=nullif(p_admin_decision,''),
      admin_message=nullif(p_admin_message,''),
      due_at=p_due_at,
      reviewed_by=auth.uid(),
      reviewed_at=now(),
      updated_at=now()
  where id=p_case_id;

  insert into public.notifications(user_id,title,body,notification_type,reference_type,reference_id)
  values (
    v_case.user_id,
    'تصمیم مدیر درباره پرونده دیرکرد',
    coalesce(nullif(p_admin_message,''),'مدیر درباره پرونده شما تصمیم ثبت کرده است. لطفاً جزئیات را در حساب کاربری بررسی کنید.'),
    'penalty_case',
    'penalty_case',
    p_case_id
  );
  return p_case_id;
end;
$$;

create or replace function public.member_respond_penalty_case(
  p_case_id uuid,
  p_member_message text
)
returns uuid
language plpgsql
security definer
set search_path = public, auth
as $$
declare
  v_case public.penalty_cases%rowtype;
begin
  select * into v_case
  from public.penalty_cases
  where id=p_case_id and user_id=auth.uid()
  for update;
  if not found then raise exception 'پرونده پیدا نشد'; end if;
  if v_case.status <> 'awaiting_member' then
    raise exception 'این پرونده در انتظار پاسخ عضو نیست';
  end if;
  if nullif(trim(coalesce(p_member_message,'')),'') is null then
    raise exception 'متن پاسخ را وارد کنید';
  end if;

  update public.penalty_cases
  set status='pending_confirmation',
      member_message=trim(p_member_message),
      updated_at=now()
  where id=p_case_id;

  if v_case.reviewed_by is not null then
    insert into public.notifications(user_id,title,body,notification_type,reference_type,reference_id)
    values (
      v_case.reviewed_by,
      'پاسخ عضو به پرونده دیرکرد',
      'عضو به تصمیم ثبت‌شده پاسخ داده است. لطفاً پرونده را بررسی و نتیجه را تأیید کنید.',
      'penalty_case',
      'penalty_case',
      p_case_id
    );
  end if;
  return p_case_id;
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

  select * into v_case from public.penalty_cases where id=p_case_id for update;
  if not found then raise exception 'پرونده پیدا نشد'; end if;
  if v_case.status <> 'pending_confirmation' then
    raise exception 'این پرونده در انتظار تأیید نهایی نیست';
  end if;

  if not exists(select 1 from public.penalty_settlements where penalty_case_id=p_case_id and status='pending') then
    raise exception 'روش تسویه‌ای برای تأیید وجود ندارد';
  end if;

  for v_settlement in
    select * from public.penalty_settlements
    where penalty_case_id=p_case_id and status='pending'
    order by created_at,id
    for update
  loop
    if v_settlement.settlement_type='membership_deduction' then
      if coalesce(v_settlement.points_amount,0) <= 0 then
        raise exception 'مقدار کسر امتیاز عضویت معتبر نیست';
      end if;
      select coalesce(sum(points_delta),0) into v_available
      from public.points_transactions
      where user_id=v_case.user_id and points_bucket in ('both','membership');
      if v_available < v_settlement.points_amount then
        raise exception 'امتیاز عضویت عضو برای این کسر کافی نیست';
      end if;
      v_key := 'penalty:'||p_case_id::text||':'||v_settlement.id::text;
      insert into public.points_transactions(
        user_id,points_delta,reason_code,description,reference_type,reference_id,
        idempotency_key,points_bucket
      ) values (
        v_case.user_id,
        -v_settlement.points_amount,
        'penalty_membership_deduction',
        'کسر امتیاز عضویت طبق تصمیم پرونده دیرکرد',
        'penalty_case',
        p_case_id,
        v_key,
        'membership'
      ) on conflict (idempotency_key) do nothing;

    elsif v_settlement.settlement_type='spendable_deduction' then
      if coalesce(v_settlement.points_amount,0) <= 0 then
        raise exception 'مقدار کسر اعتبار قابل‌مصرف معتبر نیست';
      end if;
      select coalesce(sum(points_delta),0) into v_available
      from public.points_transactions
      where user_id=v_case.user_id and points_bucket in ('both','spendable');
      if v_available < v_settlement.points_amount then
        raise exception 'اعتبار قابل‌مصرف عضو برای این کسر کافی نیست';
      end if;
      v_key := 'penalty:'||p_case_id::text||':'||v_settlement.id::text;
      insert into public.points_transactions(
        user_id,points_delta,reason_code,description,reference_type,reference_id,
        idempotency_key,points_bucket
      ) values (
        v_case.user_id,
        -v_settlement.points_amount,
        'penalty_spendable_deduction',
        'کسر اعتبار قابل‌مصرف طبق تصمیم پرونده دیرکرد',
        'penalty_case',
        p_case_id,
        v_key,
        'spendable'
      ) on conflict (idempotency_key) do nothing;
    end if;

    update public.penalty_settlements
    set status='completed',confirmed_by=auth.uid(),confirmed_at=now()
    where id=v_settlement.id;
  end loop;

  update public.penalty_cases
  set status='settled',
      settled_at=now(),
      updated_at=now(),
      admin_message=coalesce(nullif(p_admin_message,''),admin_message)
  where id=p_case_id;

  insert into public.notifications(user_id,title,body,notification_type,reference_type,reference_id)
  values (
    v_case.user_id,
    'پرونده دیرکرد تعیین تکلیف شد',
    coalesce(nullif(p_admin_message,''),'مدیر انجام تعهدات پرونده شما را تأیید کرد و پرونده بسته شد.'),
    'penalty_case',
    'penalty_case',
    p_case_id
  );
  return p_case_id;
end;
$$;

-- Returning a book must not automatically clear an administrative suspension.
create or replace function public.return_book(p_loan_id uuid)
returns book_loans
language plpgsql
security definer
set search_path to 'public', 'auth'
as $function$
declare
  v_loan public.book_loans;
begin
  if not (public.has_permission('library.manage','update') or public.is_super_admin()) then
    raise exception 'مجوز مدیریت کتابخانه ندارید';
  end if;
  select * into v_loan from public.book_loans where id=p_loan_id for update;
  if not found then raise exception 'امانت پیدا نشد'; end if;
  if v_loan.returned_at is not null then raise exception 'این کتاب قبلاً تحویل گرفته شده است'; end if;

  update public.book_loans
  set returned_at=now(),status='returned',updated_at=now()
  where id=p_loan_id returning * into v_loan;

  update public.books
  set available_copies=least(total_copies,available_copies+1),updated_at=now()
  where id=v_loan.book_id;

  return v_loan;
end;
$function$;

-- Keep the legacy RPC compatible with older installed app versions,
-- but do not let it clear account suspensions automatically.
create or replace function public.settle_user_book_fines(p_user_id uuid)
returns integer
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  n integer;
begin
  if not (public.is_super_admin() or public.has_permission('library.manage','update')) then
    raise exception 'دسترسی ندارید';
  end if;
  update public.book_fines
  set status='settled',settled_at=now()
  where user_id=p_user_id and status='open';
  get diagnostics n=row_count;
  return n;
end;
$function$;

revoke all on function public.admin_decide_penalty_case(uuid,text,text,timestamptz,jsonb) from public, anon;
revoke all on function public.member_respond_penalty_case(uuid,text) from public, anon;
revoke all on function public.admin_confirm_penalty_case(uuid,text) from public, anon;
grant execute on function public.admin_decide_penalty_case(uuid,text,text,timestamptz,jsonb) to authenticated;
grant execute on function public.member_respond_penalty_case(uuid,text) to authenticated;
grant execute on function public.admin_confirm_penalty_case(uuid,text) to authenticated;

commit;
