-- Super-admin controlled assignment and revocation of scoped forum moderators.
begin;

create or replace function public.forum_grant_moderator_scope(
  p_identifier text,p_scope_type text,p_scope_id uuid
) returns uuid language plpgsql security definer set search_path=public as $$
declare ident text:=trim(coalesce(p_identifier,'')); normalized text; n integer; target uuid;
begin
  if not public.is_super_admin() then raise exception 'فقط مدیر ارشد می‌تواند ناظر تعیین کند'; end if;
  if ident='' then raise exception 'نام کاربری یا شماره تماس را وارد کنید'; end if;
  if p_scope_type not in ('circle','hall','discussion','topic') or p_scope_id is null then
    raise exception 'محدوده فعالیت را مشخص کنید';
  end if;
  if (p_scope_type='circle' and not exists(select 1 from public.forum_circles where id=p_scope_id))
    or (p_scope_type='hall' and not exists(select 1 from public.forum_halls where id=p_scope_id))
    or (p_scope_type='discussion' and not exists(select 1 from public.forum_discussions where id=p_scope_id))
    or (p_scope_type='topic' and not exists(select 1 from public.forum_topics where id=p_scope_id)) then
    raise exception 'محدوده انتخاب‌شده پیدا نشد';
  end if;
  normalized=regexp_replace(ident,'[^0-9]','','g');
  select count(*) into n from public.profiles p
  where lower(coalesce(p.username,''))=lower(ident)
    or (length(normalized)>=10 and right(regexp_replace(coalesce(p.phone,''),'[^0-9]','','g'),10)=right(normalized,10));
  if n=0 then raise exception 'کاربری با این مشخصات پیدا نشد'; end if;
  if n>1 then raise exception 'شناسه واردشده یکتا نیست؛ نام کاربری دقیق را وارد کنید'; end if;
  select p.id into target from public.profiles p
  where lower(coalesce(p.username,''))=lower(ident)
    or (length(normalized)>=10 and right(regexp_replace(coalesce(p.phone,''),'[^0-9]','','g'),10)=right(normalized,10))
  limit 1;
  insert into public.forum_staff_assignments(user_id,staff_role,scope_type,scope_id,permissions,granted_by)
  values(target,'moderator',p_scope_type,p_scope_id,
    array['manage_topics','delete_replies','manage_reply_permissions','manage_visibility',
      'manage_discussions','manage_halls','review_reports']::text[],auth.uid())
  on conflict(user_id,staff_role,scope_type,scope_id)
  do update set permissions=excluded.permissions,granted_by=auth.uid(),updated_at=now();
  insert into public.forum_audit_log(actor_id,action,object_type,object_id,details)
  values(auth.uid(),'moderator_scope_granted','staff_assignment',null,
    jsonb_build_object('target_user_id',target,'scope_type',p_scope_type,'scope_id',p_scope_id));
  return target;
end;
$$;

create or replace function public.forum_revoke_staff_assignment(p_assignment_id uuid)
returns boolean language plpgsql security definer set search_path=public as $$
declare a public.forum_staff_assignments%rowtype;
begin
  if not public.is_super_admin() then raise exception 'فقط مدیر ارشد می‌تواند مجوز را لغو کند'; end if;
  select * into a from public.forum_staff_assignments where id=p_assignment_id for update;
  if not found then return false; end if;
  delete from public.forum_staff_assignments where id=p_assignment_id;
  insert into public.forum_audit_log(actor_id,action,object_type,object_id,details)
  values(auth.uid(),'staff_assignment_revoked','staff_assignment',a.id,
    jsonb_build_object('target_user_id',a.user_id,'staff_role',a.staff_role,'scope_type',a.scope_type,'scope_id',a.scope_id));
  return true;
end;
$$;

grant execute on function public.forum_grant_moderator_scope(text,text,uuid) to authenticated;
grant execute on function public.forum_revoke_staff_assignment(uuid) to authenticated;

commit;
