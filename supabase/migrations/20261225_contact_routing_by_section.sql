-- Change contact routing from (topic, section) to section-only.
-- Safe to rerun: keeps the newest existing assignment for each section.
begin;

do $$
declare c record;
begin
  for c in
    select conname
    from pg_constraint
    where conrelid='public.contact_routing'::regclass
      and contype='u'
  loop
    execute format('alter table public.contact_routing drop constraint %I',c.conname);
  end loop;
end $$;

with ranked as (
  select ctid,
         row_number() over (
           partition by section_key
           order by updated_at desc nulls last, created_at desc nulls last, id
         ) as rn
  from public.contact_routing
)
delete from public.contact_routing r
using ranked x
where r.ctid=x.ctid and x.rn>1;

create unique index if not exists contact_routing_section_key_uidx
  on public.contact_routing(section_key);

create or replace function public.apply_contact_routing()
returns trigger
language plpgsql
security definer
set search_path=public
as $$
begin
  -- Complaints about managers always go directly to a super administrator.
  if new.topic_key='manager_complaint' then
    select user_id into new.assigned_manager_id
    from public.user_roles
    where role='super_admin'
    order by user_id
    limit 1;
  else
    -- Every other request is routed only by its selected section.
    select cr.manager_id into new.assigned_manager_id
    from public.contact_routing cr
    where cr.section_key=new.section_key
    limit 1;
  end if;

  -- No section manager configured: leave unassigned for the super-admin queue.
  insert into public.contact_request_history(request_id,actor_id,action,new_value)
  values(new.id,new.user_id,'created',coalesce(new.assigned_manager_id::text,'unassigned'));

  return new;
end;
$$;

commit;
