-- Allow only the super admin to directly grant a scoped forum writer.
-- Writers may create new topics (گپ) only within a hall (تالار) or discussion (گفتار).
begin;

create or replace function public.forum_grant_writer_scope(
  p_identifier text,p_scope_type text,p_scope_id uuid
) returns uuid language plpgsql security definer set search_path=public as $$
declare
  ident text:=trim(coalesce(p_identifier,''));
  normalized text;
  matches_count integer;
  target uuid;
begin
  if not public.is_super_admin() then
    raise exception 'فقط مدیر ارشد می‌تواند نویسنده تعیین کند';
  end if;

  if ident='' then
    raise exception 'نام کاربری یا شماره تماس را وارد کنید';
  end if;

  if p_scope_type not in ('circle','discussion') or p_scope_id is null then
    raise exception 'محدوده نویسندگی باید یک تالار یا گفتار باشد';
  end if;

  if (p_scope_type='circle' and not exists(
        select 1 from public.forum_circles where id=p_scope_id and slug<>'sections'
      ))
     or (p_scope_type='discussion' and not exists(
        select 1 from public.forum_discussions d
        join public.forum_halls h on h.id=d.hall_id
        join public.forum_circles c on c.id=h.circle_id
        where d.id=p_scope_id and c.slug<>'sections'
      )) then
    raise exception 'محدوده انتخاب‌شده پیدا نشد';
  end if;

  normalized=regexp_replace(ident,'[^0-9]','','g');

  select count(*) into matches_count
  from public.profiles p
  where lower(coalesce(p.username,''))=lower(ident)
     or (length(normalized)>=10
       and right(regexp_replace(coalesce(p.phone,''),'[^0-9]','','g'),10)=right(normalized,10));

  if matches_count=0 then
    raise exception 'کاربری با این مشخصات پیدا نشد';
  end if;
  if matches_count>1 then
    raise exception 'شناسه واردشده یکتا نیست؛ نام کاربری دقیق را وارد کنید';
  end if;

  select p.id into target
  from public.profiles p
  where lower(coalesce(p.username,''))=lower(ident)
     or (length(normalized)>=10
       and right(regexp_replace(coalesce(p.phone,''),'[^0-9]','','g'),10)=right(normalized,10))
  limit 1;

  insert into public.forum_staff_assignments(
    user_id,staff_role,scope_type,scope_id,permissions,granted_by
  )
  values(target,'writer',p_scope_type,p_scope_id,array['create_topics']::text[],auth.uid())
  on conflict(user_id,staff_role,scope_type,scope_id)
  do update set permissions=excluded.permissions,granted_by=auth.uid(),updated_at=now();

  insert into public.forum_audit_log(actor_id,action,object_type,object_id,details)
  values(auth.uid(),'writer_scope_granted','staff_assignment',null,
    jsonb_build_object(
      'target_user_id',target,
      'scope_type',p_scope_type,
      'scope_id',p_scope_id
    ));

  return target;
end;
$$;

grant execute on function public.forum_grant_writer_scope(text,text,uuid) to authenticated;

commit;
