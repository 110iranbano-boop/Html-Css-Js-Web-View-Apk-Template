-- Scope forum moderators and assistant moderators to explicit hierarchy assignments.
-- Existing nested-comment ON DELETE CASCADE behavior is intentionally unchanged.
begin;

alter table public.forum_staff_assignments
  drop constraint if exists forum_staff_assignments_staff_role_check;
alter table public.forum_staff_assignments
  add constraint forum_staff_assignments_staff_role_check
  check (staff_role in ('writer','moderator','assistant_moderator'));

create or replace function public.forum_scope_contains(
  p_staff_scope_type text,p_staff_scope_id uuid,p_node_type text,p_node_id uuid
) returns boolean language sql stable security definer set search_path=public as $$
  select case
    when p_staff_scope_type='circle' then
      case p_node_type
        when 'circle' then p_staff_scope_id=p_node_id
        when 'hall' then exists(select 1 from public.forum_halls h where h.id=p_node_id and h.circle_id=p_staff_scope_id)
        when 'discussion' then exists(select 1 from public.forum_discussions d join public.forum_halls h on h.id=d.hall_id where d.id=p_node_id and h.circle_id=p_staff_scope_id)
        when 'topic' then exists(select 1 from public.forum_topics t join public.forum_discussions d on d.id=t.discussion_id join public.forum_halls h on h.id=d.hall_id where t.id=p_node_id and h.circle_id=p_staff_scope_id)
        else false end
    when p_staff_scope_type='hall' then
      case p_node_type
        when 'hall' then p_staff_scope_id=p_node_id
        when 'discussion' then exists(select 1 from public.forum_discussions d where d.id=p_node_id and d.hall_id=p_staff_scope_id)
        when 'topic' then exists(select 1 from public.forum_topics t join public.forum_discussions d on d.id=t.discussion_id where t.id=p_node_id and d.hall_id=p_staff_scope_id)
        else false end
    when p_staff_scope_type='discussion' then
      case p_node_type
        when 'discussion' then p_staff_scope_id=p_node_id
        when 'topic' then exists(select 1 from public.forum_topics t where t.id=p_node_id and t.discussion_id=p_staff_scope_id)
        else false end
    when p_staff_scope_type='topic' then p_node_type='topic' and p_staff_scope_id=p_node_id
    else false end;
$$;

create or replace function public.forum_has_staff_permission(
  p_permission text,p_scope_type text,p_scope_id uuid
) returns boolean language sql stable security definer set search_path=public as $$
  select public.is_super_admin()
    or exists(
      select 1 from public.forum_staff_assignments a
      where a.user_id=auth.uid()
        and a.staff_role='moderator'
        and public.forum_scope_contains(a.scope_type,a.scope_id,p_scope_type,p_scope_id)
        and p_permission in ('manage_topics','delete_replies','manage_reply_permissions',
          'manage_visibility','manage_discussions','manage_halls','review_reports')
    )
    or exists(
      select 1 from public.forum_staff_assignments a
      where a.user_id=auth.uid() and a.staff_role='assistant_moderator'
        and p_permission=any(a.permissions)
        and public.forum_scope_contains(a.scope_type,a.scope_id,p_scope_type,p_scope_id)
    );
$$;

create or replace function public.forum_user_assigned_to_node(p_node_type text,p_node_id uuid)
returns boolean language sql stable security definer set search_path=public as $$
  select exists(
    select 1 from public.forum_staff_assignments a
    where a.user_id=auth.uid()
      and a.staff_role in ('moderator','assistant_moderator')
      and (a.staff_role='moderator'
        or a.permissions && array['manage_topics','manage_visibility','review_reports']::text[])
      and public.forum_scope_contains(a.scope_type,a.scope_id,p_node_type,p_node_id)
  );
$$;

create or replace function public.forum_can_view_circle(p_id uuid)
returns boolean language sql stable security definer set search_path=public as $$
  select exists(select 1 from public.forum_circles c where c.id=p_id
    and c.is_visible and public.forum_user_matches(c.access_mode,c.allowed_level_ids,c.allowed_user_ids))
    or public.forum_user_assigned_to_node('circle',p_id)
    or public.is_super_admin();
$$;

create or replace function public.forum_can_view_hall(p_id uuid)
returns boolean language sql stable security definer set search_path=public as $$
  select exists(select 1 from public.forum_halls h join public.forum_circles c on c.id=h.circle_id
    where h.id=p_id and h.is_visible and c.is_visible
      and public.forum_user_matches(c.access_mode,c.allowed_level_ids,c.allowed_user_ids)
      and public.forum_user_matches(h.access_mode,h.allowed_level_ids,h.allowed_user_ids))
    or public.forum_user_assigned_to_node('hall',p_id)
    or public.is_super_admin();
$$;

create or replace function public.forum_can_view_discussion(p_id uuid)
returns boolean language sql stable security definer set search_path=public as $$
  select exists(select 1 from public.forum_discussions d
    join public.forum_halls h on h.id=d.hall_id join public.forum_circles c on c.id=h.circle_id
    where d.id=p_id and d.is_visible and h.is_visible and c.is_visible
      and public.forum_user_matches(c.access_mode,c.allowed_level_ids,c.allowed_user_ids)
      and public.forum_user_matches(h.access_mode,h.allowed_level_ids,h.allowed_user_ids)
      and public.forum_user_matches(d.access_mode,d.allowed_level_ids,d.allowed_user_ids))
    or public.forum_user_assigned_to_node('discussion',p_id)
    or public.is_super_admin();
$$;

create or replace function public.forum_can_view_topic(p_id uuid)
returns boolean language sql stable security definer set search_path=public as $$
  select exists(select 1 from public.forum_topics t
    join public.forum_discussions d on d.id=t.discussion_id
    join public.forum_halls h on h.id=d.hall_id join public.forum_circles c on c.id=h.circle_id
    where t.id=p_id and t.status in ('published','locked') and t.is_active and t.is_visible
      and d.is_visible and h.is_visible and c.is_visible
      and public.forum_user_matches(c.access_mode,c.allowed_level_ids,c.allowed_user_ids)
      and public.forum_user_matches(h.access_mode,h.allowed_level_ids,h.allowed_user_ids)
      and public.forum_user_matches(d.access_mode,d.allowed_level_ids,d.allowed_user_ids)
      and (t.access_mode='inherit' or public.forum_user_matches(t.access_mode,t.allowed_level_ids,t.allowed_user_ids)))
    or public.forum_user_assigned_to_node('topic',p_id)
    or (public.is_super_admin() and exists(select 1 from public.forum_topics t where t.id=p_id));
$$;

-- A moderator can submit requests only inside their assigned scope.
create or replace function public.forum_submit_manager_request(
  p_request_type text,p_identifier text,p_scope_type text,p_scope_id uuid,
  p_permissions text[],p_description text
) returns uuid language plpgsql security definer set search_path=public as $$
declare target uuid; request_id uuid; ident text; normalized text; matches_count integer;
begin
  if auth.uid() is null then raise exception 'برای ثبت درخواست وارد حساب شوید'; end if;
  if p_request_type not in ('assistant_moderator','writer','other') then raise exception 'نوع درخواست نامعتبر است'; end if;
  if p_scope_type not in ('circle','hall','discussion','topic') or p_scope_id is null then
    raise exception 'محدوده درخواست را مشخص کنید';
  end if;
  if not exists(select 1 from public.forum_staff_assignments a
    where a.user_id=auth.uid() and a.staff_role='moderator'
      and public.forum_scope_contains(a.scope_type,a.scope_id,p_scope_type,p_scope_id)) then
    raise exception 'فقط ناظر همان محدوده می‌تواند برای آن درخواست ثبت کند';
  end if;
  if exists(select 1 from unnest(coalesce(p_permissions,'{}'::text[])) x
    where x not in ('manage_topics','manage_visibility','manage_reply_permissions',
      'manage_discussions','manage_halls','review_reports','delete_replies','create_topics')) then
    raise exception 'یکی از مجوزهای درخواستی معتبر نیست';
  end if;
  if p_request_type='assistant_moderator'
     and (coalesce(cardinality(p_permissions),0)=0 or 'create_topics'=any(coalesce(p_permissions,'{}'::text[]))) then
    raise exception 'مجوزهای دستیار ناظر معتبر نیست';
  end if;
  if p_request_type='writer' and coalesce(cardinality(p_permissions),0)>0
     and p_permissions<>array['create_topics']::text[] then
    raise exception 'درخواست نویسنده فقط مجوز ایجاد گپ دارد';
  end if;
  if length(trim(coalesce(p_description,'')))<3 then raise exception 'شرح درخواست را کامل کنید'; end if;
  ident=trim(coalesce(p_identifier,''));
  if p_request_type<>'other' and ident='' then raise exception 'نام کاربری یا شماره تماس کاربر را وارد کنید'; end if;
  if p_request_type<>'other' then
    normalized=regexp_replace(ident,'[^0-9]','','g');
    select count(*) into matches_count from public.profiles p
    where lower(coalesce(p.username,''))=lower(ident)
       or (length(normalized)>=10 and right(regexp_replace(coalesce(p.phone,''),'[^0-9]','','g'),10)=right(normalized,10));
    if matches_count=0 then raise exception 'کاربری با این مشخصات پیدا نشد؛ شناسه را دقیق‌تر وارد کنید'; end if;
    if matches_count>1 then raise exception 'این شناسه دقیق نیست؛ لطفاً نام کاربری یا شماره تماس کامل‌تری وارد کنید'; end if;
    select p.id into target from public.profiles p
    where lower(coalesce(p.username,''))=lower(ident)
       or (length(normalized)>=10 and right(regexp_replace(coalesce(p.phone,''),'[^0-9]','','g'),10)=right(normalized,10))
    limit 1;
    if target=auth.uid() then raise exception 'نمی‌توانید برای خودتان درخواست ثبت کنید'; end if;
  end if;
  insert into public.forum_manager_requests(
    requester_id,request_type,target_user_id,target_identifier,scope_type,scope_id,requested_permissions,description
  ) values(auth.uid(),p_request_type,target,nullif(ident,''),p_scope_type,p_scope_id,
    coalesce(p_permissions,'{}'),trim(p_description)) returning id into request_id;
  insert into public.forum_audit_log(actor_id,action,object_type,object_id,details)
  values(auth.uid(),'request_submitted','manager_request',request_id,
    jsonb_build_object('type',p_request_type,'scope_type',p_scope_type,'scope_id',p_scope_id));
  return request_id;
end;
$$;

create or replace function public.forum_review_manager_request(
  p_request_id uuid,p_decision text,p_permissions text[] default null,p_review_note text default null
) returns boolean language plpgsql security definer set search_path=public as $$
declare r public.forum_manager_requests%rowtype; final_permissions text[];
begin
  if not public.is_super_admin() then raise exception 'فقط مدیر ارشد مجاز به بررسی درخواست است'; end if;
  if p_decision not in ('approved','rejected') then raise exception 'تصمیم نامعتبر است'; end if;
  select * into r from public.forum_manager_requests where id=p_request_id for update;
  if not found or r.status<>'pending' then raise exception 'درخواست در دسترس نیست یا قبلاً بررسی شده است'; end if;
  final_permissions=coalesce(p_permissions,r.requested_permissions,'{}'::text[]);
  if exists(select 1 from unnest(final_permissions) x
    where x not in ('manage_topics','manage_visibility','manage_reply_permissions',
      'manage_discussions','manage_halls','review_reports','delete_replies','create_topics')) then
    raise exception 'مجوز انتخاب‌شده معتبر نیست';
  end if;
  if p_decision='approved' and r.request_type='assistant_moderator'
     and (cardinality(final_permissions)=0 or 'create_topics'=any(final_permissions)) then
    raise exception 'برای دستیار ناظر فقط مجوزهای نظارتی معتبر است';
  end if;
  if p_decision='approved' and r.request_type='writer' then
    if r.target_user_id is null or r.scope_type is null or r.scope_id is null then raise exception 'اطلاعات درخواست کامل نیست'; end if;
    insert into public.forum_staff_assignments(user_id,staff_role,scope_type,scope_id,permissions,granted_by)
    values(r.target_user_id,'writer',r.scope_type,r.scope_id,array['create_topics'],auth.uid())
    on conflict(user_id,staff_role,scope_type,scope_id)
    do update set permissions=excluded.permissions,granted_by=auth.uid(),updated_at=now();
  elsif p_decision='approved' and r.request_type='assistant_moderator' then
    if r.target_user_id is null or r.scope_type is null or r.scope_id is null then raise exception 'اطلاعات درخواست کامل نیست'; end if;
    insert into public.forum_staff_assignments(user_id,staff_role,scope_type,scope_id,permissions,granted_by)
    values(r.target_user_id,'assistant_moderator',r.scope_type,r.scope_id,final_permissions,auth.uid())
    on conflict(user_id,staff_role,scope_type,scope_id)
    do update set permissions=excluded.permissions,granted_by=auth.uid(),updated_at=now();
  end if;
  update public.forum_manager_requests set status=p_decision,reviewed_by=auth.uid(),
    review_note=p_review_note,reviewed_at=now() where id=p_request_id;
  insert into public.forum_audit_log(actor_id,action,object_type,object_id,details)
  values(auth.uid(),'request_'||p_decision,'manager_request',p_request_id,
    jsonb_build_object('target_user_id',r.target_user_id,'permissions',final_permissions,'note',p_review_note));
  return true;
end;
$$;

-- Only scoped moderators/assistants or the super admin can review reports and manage content.
drop policy if exists forum_topics_read_hierarchy on public.forum_topics;
create policy forum_topics_read_hierarchy on public.forum_topics for select to anon,authenticated
using (public.forum_can_view_topic(id)
  or public.forum_has_staff_permission('manage_topics','topic',id));

drop policy if exists forum_comments_read_hierarchy on public.forum_comments;
create policy forum_comments_read_hierarchy on public.forum_comments for select to anon,authenticated
using ((status='published' and public.forum_can_view_topic(topic_id))
  or public.forum_has_staff_permission('manage_topics','topic',topic_id)
  or public.is_super_admin());

drop policy if exists forum_images_read_hierarchy on public.forum_topic_images;
create policy forum_images_read_hierarchy on public.forum_topic_images for select to anon,authenticated
using (public.forum_can_view_topic(topic_id)
  or public.forum_has_staff_permission('manage_topics','topic',topic_id));

drop policy if exists forum_topics_staff_update on public.forum_topics;
create policy forum_topics_staff_update on public.forum_topics for update to authenticated
using (public.forum_has_staff_permission('manage_topics','topic',id)
  or public.forum_has_staff_permission('manage_visibility','topic',id)
  or public.forum_has_staff_permission('manage_reply_permissions','topic',id)
  or public.is_super_admin())
with check (public.forum_has_staff_permission('manage_topics','topic',id)
  or public.forum_has_staff_permission('manage_visibility','topic',id)
  or public.forum_has_staff_permission('manage_reply_permissions','topic',id)
  or public.is_super_admin());

drop policy if exists "forum comments moderators update" on public.forum_comments;
drop policy if exists forum_comments_owner_or_admin_update on public.forum_comments;
create policy forum_comments_owner_or_scoped_staff_update on public.forum_comments
for update to authenticated
using (user_id=auth.uid() or public.forum_has_staff_permission('delete_replies','topic',topic_id) or public.is_super_admin())
with check (user_id=auth.uid() or public.forum_has_staff_permission('delete_replies','topic',topic_id) or public.is_super_admin());

drop policy if exists forum_comments_owner_delete on public.forum_comments;
create policy forum_comments_owner_delete on public.forum_comments for delete to authenticated
using (user_id=auth.uid()
  or public.forum_has_staff_permission('delete_replies','topic',topic_id)
  or public.is_super_admin());

drop policy if exists forum_requests_moderator_insert on public.forum_manager_requests;
create policy forum_requests_moderator_insert on public.forum_manager_requests for insert to authenticated
with check (requester_id=auth.uid() and exists(
  select 1 from public.forum_staff_assignments a
  where a.user_id=auth.uid() and a.staff_role='moderator'
    and public.forum_scope_contains(a.scope_type,a.scope_id,scope_type,scope_id)
));

grant execute on function public.forum_scope_contains(text,uuid,text,uuid) to authenticated;
grant execute on function public.forum_has_staff_permission(text,text,uuid) to authenticated;
grant execute on function public.forum_user_assigned_to_node(text,uuid) to authenticated;
grant execute on function public.forum_submit_manager_request(text,text,text,uuid,text[],text) to authenticated;
grant execute on function public.forum_review_manager_request(uuid,text,text[],text) to authenticated;

commit;
