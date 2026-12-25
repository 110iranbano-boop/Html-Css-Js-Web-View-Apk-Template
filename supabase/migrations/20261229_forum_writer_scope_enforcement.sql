-- Remove the legacy unscoped topic-creation grant; writers must have an explicit node assignment.
begin;
create or replace function public.forum_can_create_topic(p_discussion_id uuid)
returns boolean language sql stable security definer set search_path=public as $$
  select auth.uid() is not null and (
    public.is_super_admin()
    or exists(
      select 1 from public.forum_staff_assignments a
      join public.forum_discussions d on d.id=p_discussion_id
      join public.forum_halls h on h.id=d.hall_id
      where a.user_id=auth.uid() and a.staff_role='writer'
        and (
          (a.scope_type='circle' and a.scope_id=h.circle_id)
          or (a.scope_type='hall' and a.scope_id=h.id)
          or (a.scope_type='discussion' and a.scope_id=d.id)
        )
    )
  );
$$;
grant execute on function public.forum_can_create_topic(uuid) to authenticated;
commit;
