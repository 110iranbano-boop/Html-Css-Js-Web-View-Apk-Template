-- Structured discussion forum: circles -> halls -> discussions -> topics.
-- Additive migration: legacy topics/comments/images are retained and backfilled.
begin;

create table if not exists public.forum_circles (
  id uuid primary key default gen_random_uuid(),
  slug text not null unique,
  title text not null,
  description text,
  icon text,
  sort_order int not null default 0,
  is_visible boolean not null default true,
  access_mode text not null default 'public' check (access_mode in ('public','levels','managers','users')),
  allowed_level_ids bigint[] not null default '{}',
  allowed_user_ids uuid[] not null default '{}',
  reply_enabled boolean not null default true,
  reply_mode text not null default 'public' check (reply_mode in ('public','levels','managers','users','disabled')),
  reply_level_ids bigint[] not null default '{}',
  reply_user_ids uuid[] not null default '{}',
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.forum_halls (
  id uuid primary key default gen_random_uuid(),
  circle_id uuid not null references public.forum_circles(id) on delete cascade,
  slug text not null,
  title text not null,
  description text,
  icon text,
  sort_order int not null default 0,
  is_visible boolean not null default true,
  access_mode text not null default 'public' check (access_mode in ('public','levels','managers','users')),
  allowed_level_ids bigint[] not null default '{}',
  allowed_user_ids uuid[] not null default '{}',
  reply_enabled boolean not null default true,
  reply_mode text not null default 'public' check (reply_mode in ('public','levels','managers','users','disabled')),
  reply_level_ids bigint[] not null default '{}',
  reply_user_ids uuid[] not null default '{}',
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(circle_id,slug)
);

create table if not exists public.forum_discussions (
  id uuid primary key default gen_random_uuid(),
  hall_id uuid not null references public.forum_halls(id) on delete cascade,
  slug text not null,
  title text not null,
  description text,
  sort_order int not null default 0,
  is_visible boolean not null default true,
  access_mode text not null default 'public' check (access_mode in ('public','levels','managers','users')),
  allowed_level_ids bigint[] not null default '{}',
  allowed_user_ids uuid[] not null default '{}',
  reply_enabled boolean not null default true,
  reply_mode text not null default 'public' check (reply_mode in ('public','levels','managers','users','disabled')),
  reply_level_ids bigint[] not null default '{}',
  reply_user_ids uuid[] not null default '{}',
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(hall_id,slug)
);

alter table public.forum_topics
  add column if not exists discussion_id uuid references public.forum_discussions(id) on delete set null,
  add column if not exists is_featured boolean not null default false,
  add column if not exists is_active boolean not null default true,
  add column if not exists is_visible boolean not null default true,
  add column if not exists access_mode text not null default 'inherit',
  add column if not exists allowed_level_ids bigint[] not null default '{}',
  add column if not exists allowed_user_ids uuid[] not null default '{}',
  add column if not exists reply_enabled boolean not null default true,
  add column if not exists reply_mode text not null default 'inherit',
  add column if not exists reply_level_ids bigint[] not null default '{}',
  add column if not exists reply_user_ids uuid[] not null default '{}';

alter table public.forum_topics drop constraint if exists forum_topics_access_mode_check;
alter table public.forum_topics add constraint forum_topics_access_mode_check
  check (access_mode in ('inherit','public','levels','managers','users'));
alter table public.forum_topics drop constraint if exists forum_topics_reply_mode_check;
alter table public.forum_topics add constraint forum_topics_reply_mode_check
  check (reply_mode in ('inherit','public','levels','managers','users','disabled'));

create table if not exists public.forum_staff_assignments (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  staff_role text not null check (staff_role in ('writer','assistant_moderator')),
  scope_type text not null check (scope_type in ('circle','hall','discussion','topic')),
  scope_id uuid,
  permissions text[] not null default '{}',
  granted_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(user_id,staff_role,scope_type,scope_id)
);

create table if not exists public.forum_manager_requests (
  id uuid primary key default gen_random_uuid(),
  requester_id uuid not null references auth.users(id) on delete cascade,
  request_type text not null check (request_type in ('assistant_moderator','writer','other')),
  target_user_id uuid references auth.users(id) on delete set null,
  target_identifier text,
  scope_type text check (scope_type in ('circle','hall','discussion','topic')),
  scope_id uuid,
  requested_permissions text[] not null default '{}',
  description text not null,
  status text not null default 'pending' check (status in ('pending','approved','rejected')),
  reviewed_by uuid references auth.users(id) on delete set null,
  review_note text,
  reviewed_at timestamptz,
  created_at timestamptz not null default now()
);

create table if not exists public.forum_audit_log (
  id bigint generated always as identity primary key,
  actor_id uuid references auth.users(id) on delete set null,
  action text not null,
  object_type text not null,
  object_id uuid,
  details jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

create or replace function public.audit_forum_change()
returns trigger language plpgsql security definer set search_path=public as $$
declare v_id uuid; v_payload jsonb;
begin
 if TG_OP='DELETE' then
   v_id=old.id;
   v_payload=to_jsonb(old)-'body'-'allowed_user_ids'-'reply_user_ids';
 else
   v_id=new.id;
   v_payload=to_jsonb(new)-'body'-'allowed_user_ids'-'reply_user_ids';
 end if;
 insert into public.forum_audit_log(actor_id,action,object_type,object_id,details)
 values(auth.uid(),lower(TG_OP),TG_TABLE_NAME,v_id,coalesce(v_payload,'{}'::jsonb));
 if TG_OP='DELETE' then return old; else return new; end if;
end;
$$;

drop trigger if exists forum_audit_circles on public.forum_circles;
create trigger forum_audit_circles after insert or update or delete on public.forum_circles
for each row execute function public.audit_forum_change();
drop trigger if exists forum_audit_halls on public.forum_halls;
create trigger forum_audit_halls after insert or update or delete on public.forum_halls
for each row execute function public.audit_forum_change();
drop trigger if exists forum_audit_discussions on public.forum_discussions;
create trigger forum_audit_discussions after insert or update or delete on public.forum_discussions
for each row execute function public.audit_forum_change();
drop trigger if exists forum_audit_topics on public.forum_topics;
create trigger forum_audit_topics after insert or update or delete on public.forum_topics
for each row execute function public.audit_forum_change();
drop trigger if exists forum_audit_comments on public.forum_comments;
create trigger forum_audit_comments after insert or update or delete on public.forum_comments
for each row execute function public.audit_forum_change();
drop trigger if exists forum_audit_staff on public.forum_staff_assignments;
create trigger forum_audit_staff after insert or update or delete on public.forum_staff_assignments
for each row execute function public.audit_forum_change();

create table if not exists public.forum_reports (
  id uuid primary key default gen_random_uuid(),
  reporter_id uuid not null references auth.users(id) on delete cascade,
  target_type text not null check (target_type in ('topic','comment')),
  target_id uuid not null,
  topic_id uuid not null references public.forum_topics(id) on delete cascade,
  reason text not null check (length(trim(reason)) between 3 and 120),
  details text,
  status text not null default 'pending' check (status in ('pending','reviewed','dismissed')),
  reviewed_by uuid references auth.users(id) on delete set null,
  review_note text,
  reviewed_at timestamptz,
  created_at timestamptz not null default now()
);
create index if not exists forum_reports_status_idx on public.forum_reports(status,created_at desc);
create index if not exists forum_reports_topic_idx on public.forum_reports(topic_id,created_at desc);

create index if not exists forum_halls_circle_sort_idx on public.forum_halls(circle_id,sort_order);
create index if not exists forum_discussions_hall_sort_idx on public.forum_discussions(hall_id,sort_order);
create index if not exists forum_topics_discussion_created_idx on public.forum_topics(discussion_id,created_at desc);
create index if not exists forum_staff_user_idx on public.forum_staff_assignments(user_id);
create index if not exists forum_requests_status_idx on public.forum_manager_requests(status,created_at desc);

-- Update the existing user guide to match the new forum vocabulary.
update public.section_guides
set title='راهنمای محفل گفت‌وگو',
    body='ساختار محفل گفت‌وگو از محفل‌ها، تالارها، گفتارها و گپ‌ها تشکیل شده است. ابتدا محفل و تالار موردنظر را انتخاب کنید، سپس وارد گفتار شوید. هر گفتار می‌تواند چند گپ مستقل داشته باشد. برای ایجاد گپ یا ارسال پاسخ، وارد حساب کاربری شوید و مجوز لازم را داشته باشید. رعایت احترام و ضوابط گفت‌وگو الزامی است.'
where section_key='forum' and audience='user' and title='گفت‌وگو در تالار';

-- Seed the six initial circles and their halls without duplicating existing setup.
insert into public.forum_circles(slug,title,description,icon,sort_order)
values
 ('sections','محفل بخش‌های مجموعه','گفت‌وگوهای مرتبط با بخش‌های مختلف کافه‌کتاب سیمرغ','▦',10),
 ('library','محفل کتابخانه','مطالعه، معرفی و نقد کتاب','📚',20),
 ('general','محفل عمومی','گفت‌وگوهای عمومی اعضا','☘',30),
 ('bookkeepers','محفل رده کتابیاران','ویژه کتابیاران و رده‌های بالاتر','📖',40),
 ('managers','محفل رده مدیران','فضای اختصاصی مدیران مجموعه','⚙',50),
 ('local','محفل بومی','تاریخ، فرهنگ و هویت بومی','🏛',60)
on conflict(slug) do nothing;

insert into public.forum_halls(circle_id,slug,title,description,sort_order)
select c.id,v.slug,v.title,v.description,v.ord
from (values
 ('sections','home','خانه','موضوعات مرتبط با صفحه اصلی',10),
 ('sections','library','کتابخانه','موضوعات مرتبط با کتابخانه',20),
 ('sections','cafe','کافه','موضوعات مرتبط با کافه',30),
 ('sections','store','فروشگاه','موضوعات مرتبط با فروشگاه',40),
 ('sections','events','رویدادها','موضوعات مرتبط با رویدادها',50),
 ('sections','forum','محفل گفت‌وگو','موضوعات مرتبط با انجمن',60),
 ('sections','account','حساب کاربری','موضوعات مرتبط با حساب اعضا',70),
 ('sections','contact','ارتباط با مدیران','موضوعات مرتبط با ارتباط با مدیران',80),
 ('sections','cart','سبد خرید','موضوعات مرتبط با سبد خرید',90),
 ('sections','mine','درخواست‌های من','موضوعات مرتبط با درخواست‌های اعضا',100),
 ('sections','notifs','اعلان‌ها','موضوعات مرتبط با اعلان‌ها',110),
 ('library','weekly-meetup','دورهمی هفتگی','جلسات و گفت‌وگوهای هفتگی کتاب',10),
 ('library','reviews','نقد و بررسی کتب','نقد و بررسی و تبادل نظر درباره کتاب‌ها',20),
 ('library','literature','ادبیات','شعر، داستان و ادبیات',30),
 ('library','history-culture','تاریخ و فرهنگ','کتاب‌ها و مباحث تاریخی و فرهنگی',40),
 ('general','politics-society','سیاسی و اجتماعی','گفت‌وگوهای سیاسی و اجتماعی',10),
 ('general','fun','خندوانه','گپ‌های سبک و سرگرم‌کننده',20),
 ('general','chat','گپ','گفت‌وگوهای آزاد',30),
 ('local','history','تاریخی','تاریخ منطقه و بلادشاپور',10),
 ('local','people','اشخاص','شخصیت‌ها و چهره‌های بومی',20),
 ('local','city-events','رویدادهای شهری','رویدادهای شهر و منطقه',30),
 ('bookkeepers','bookkeepers-chat','گفت‌وگوی کتابیاران','ویژه کتابیاران و رده‌های بالاتر',10),
 ('managers','managers-chat','گفت‌وگوی مدیران','فضای هماهنگی مدیران',10)
) as v(circle_slug,slug,title,description,ord)
join public.forum_circles c on c.slug=v.circle_slug
on conflict(circle_id,slug) do nothing;

-- Role-based visibility for the two restricted circles.
update public.forum_circles set access_mode='managers' where slug='managers';
update public.forum_circles
set access_mode='levels',
    allowed_level_ids=(
      select coalesce(array_agg(ml.id order by ml.sort_order,ml.id),'{}'::bigint[])
      from public.membership_levels ml
      where ml.is_active
        and ml.min_points >= (
          select base.min_points
          from public.membership_levels base
          where base.id=3
          limit 1
        )
    )
where slug='bookkeepers';

-- Every hall initially receives a default discussion so legacy topics can be retained.
insert into public.forum_discussions(hall_id,slug,title,description,sort_order)
select h.id,'general','گفتار عمومی','گفتار پیش‌فرض برای آغاز گفت‌وگوها',10
from public.forum_halls h
on conflict(hall_id,slug) do nothing;

-- Existing topics are linked to the default discussion in a legacy hall.
with target as (
  select h.id as hall_id,d.id as discussion_id
  from public.forum_halls h join public.forum_discussions d on d.hall_id=h.id and d.slug='general'
  where h.slug='forum'
)
update public.forum_topics t set discussion_id=target.discussion_id
from target where t.discussion_id is null;

create or replace function public.forum_is_manager()
returns boolean language sql stable security definer set search_path=public as $$
  select public.is_super_admin()
    or exists(select 1 from public.user_roles ur where ur.user_id=auth.uid() and ur.role='admin');
$$;

create or replace function public.forum_has_staff_permission(
  p_permission text,p_scope_type text,p_scope_id uuid
) returns boolean language sql stable security definer set search_path=public as $$
  select public.is_super_admin()
    or exists(select 1 from public.user_roles ur where ur.user_id=auth.uid() and ur.role='admin')
    or (case p_permission
      when 'manage_topics' then has_permission('forum.moderate','update')
      when 'delete_replies' then has_permission('forum.moderate','delete')
      when 'manage_reply_permissions' then has_permission('forum.moderate','update')
      when 'manage_visibility' then has_permission('forum.moderate','update')
      when 'manage_discussions' then has_permission('forum.moderate','update')
      when 'manage_halls' then has_permission('forum.moderate','update')
      when 'review_reports' then has_permission('forum.moderate','view')
      else false end)
    or exists(
      select 1 from public.forum_staff_assignments a
      where a.user_id=auth.uid() and a.staff_role='assistant_moderator'
        and p_permission=any(a.permissions)
        and (
          (a.scope_type='circle' and (
            (p_scope_type='circle' and a.scope_id=p_scope_id)
            or (p_scope_type='hall' and exists(select 1 from public.forum_halls h where h.id=p_scope_id and h.circle_id=a.scope_id))
            or (p_scope_type='discussion' and exists(select 1 from public.forum_discussions d join public.forum_halls h on h.id=d.hall_id where d.id=p_scope_id and h.circle_id=a.scope_id))
            or (p_scope_type='topic' and exists(select 1 from public.forum_topics t join public.forum_discussions d on d.id=t.discussion_id join public.forum_halls h on h.id=d.hall_id where t.id=p_scope_id and h.circle_id=a.scope_id))
          ))
          or (a.scope_type='hall' and (
            (p_scope_type='hall' and a.scope_id=p_scope_id)
            or (p_scope_type='discussion' and exists(select 1 from public.forum_discussions d where d.id=p_scope_id and d.hall_id=a.scope_id))
            or (p_scope_type='topic' and exists(select 1 from public.forum_topics t join public.forum_discussions d on d.id=t.discussion_id where t.id=p_scope_id and d.hall_id=a.scope_id))
          ))
          or (a.scope_type='discussion' and (
            (p_scope_type='discussion' and a.scope_id=p_scope_id)
            or (p_scope_type='topic' and exists(select 1 from public.forum_topics t where t.id=p_scope_id and t.discussion_id=a.scope_id))
          ))
          or (a.scope_type='topic' and p_scope_type='topic' and a.scope_id=p_scope_id)
        )
    );
$$;

create or replace function public.forum_user_matches(
  p_mode text,p_level_ids bigint[],p_user_ids uuid[]
) returns boolean language sql stable security definer set search_path=public as $$
  select case p_mode
    when 'public' then true
    when 'managers' then public.forum_is_manager()
    when 'users' then auth.uid()=any(coalesce(p_user_ids,'{}'::uuid[]))
    when 'levels' then exists(
      select 1 from public.profiles p
      where p.id=auth.uid() and p.membership_level_id=any(coalesce(p_level_ids,'{}'::bigint[]))
    )
    else false
  end;
$$;

create or replace function public.forum_user_assigned_to_node(p_node_type text,p_node_id uuid)
returns boolean language sql stable security definer set search_path=public as $$
  select exists(
    select 1
    from public.forum_staff_assignments a
    left join public.forum_halls ah on a.scope_type='hall' and ah.id=a.scope_id
    left join public.forum_discussions ad on a.scope_type='discussion' and ad.id=a.scope_id
    left join public.forum_halls adh on adh.id=ad.hall_id
    left join public.forum_topics at on a.scope_type='topic' and at.id=a.scope_id
    left join public.forum_discussions atd on atd.id=at.discussion_id
    left join public.forum_halls ath on ath.id=atd.hall_id
    where a.user_id=auth.uid() and (
      (p_node_type='circle' and (
        (a.scope_type='circle' and a.scope_id=p_node_id)
        or (a.scope_type='hall' and ah.circle_id=p_node_id)
        or (a.scope_type='discussion' and adh.circle_id=p_node_id)
        or (a.scope_type='topic' and ath.circle_id=p_node_id)
      ))
      or (p_node_type='hall' and exists(select 1 from public.forum_halls h where h.id=p_node_id and (
        (a.scope_type='circle' and h.circle_id=a.scope_id)
        or (a.scope_type='hall' and a.scope_id=h.id)
        or (a.scope_type='discussion' and ad.hall_id=h.id)
        or (a.scope_type='topic' and ath.id=h.id)
      )))
      or (p_node_type='discussion' and exists(select 1 from public.forum_discussions d join public.forum_halls h on h.id=d.hall_id where d.id=p_node_id and (
        (a.scope_type='circle' and h.circle_id=a.scope_id)
        or (a.scope_type='hall' and h.id=a.scope_id)
        or (a.scope_type='discussion' and a.scope_id=d.id)
        or (a.scope_type='topic' and at.discussion_id=d.id)
      )))
      or (p_node_type='topic' and exists(select 1 from public.forum_topics t join public.forum_discussions d on d.id=t.discussion_id join public.forum_halls h on h.id=d.hall_id where t.id=p_node_id and (
        (a.scope_type='circle' and h.circle_id=a.scope_id)
        or (a.scope_type='hall' and h.id=a.scope_id)
        or (a.scope_type='discussion' and d.id=a.scope_id)
        or (a.scope_type='topic' and a.scope_id=t.id)
      )))
    )
  );
$$;

create or replace function public.forum_can_view_circle(p_id uuid)
returns boolean language sql stable security definer set search_path=public as $$
  select exists(select 1 from public.forum_circles c where c.id=p_id
    and c.is_visible and public.forum_user_matches(c.access_mode,c.allowed_level_ids,c.allowed_user_ids))
    or public.forum_user_assigned_to_node('circle',p_id)
    or has_permission('forum.moderate','view')
    or public.is_super_admin();
$$;

create or replace function public.forum_can_view_hall(p_id uuid)
returns boolean language sql stable security definer set search_path=public as $$
  select exists(select 1 from public.forum_halls h
    join public.forum_circles c on c.id=h.circle_id
    where h.id=p_id and h.is_visible and c.is_visible
      and public.forum_user_matches(c.access_mode,c.allowed_level_ids,c.allowed_user_ids)
      and public.forum_user_matches(h.access_mode,h.allowed_level_ids,h.allowed_user_ids))
    or public.forum_user_assigned_to_node('hall',p_id)
    or has_permission('forum.moderate','view')
    or public.is_super_admin();
$$;

create or replace function public.forum_can_view_discussion(p_id uuid)
returns boolean language sql stable security definer set search_path=public as $$
  select exists(select 1 from public.forum_discussions d
    join public.forum_halls h on h.id=d.hall_id
    join public.forum_circles c on c.id=h.circle_id
    where d.id=p_id and d.is_visible and h.is_visible and c.is_visible
      and public.forum_user_matches(c.access_mode,c.allowed_level_ids,c.allowed_user_ids)
      and public.forum_user_matches(h.access_mode,h.allowed_level_ids,h.allowed_user_ids)
      and public.forum_user_matches(d.access_mode,d.allowed_level_ids,d.allowed_user_ids))
    or public.forum_user_assigned_to_node('discussion',p_id)
    or has_permission('forum.moderate','view')
    or public.is_super_admin();
$$;

create or replace function public.forum_can_view_topic(p_id uuid)
returns boolean language sql stable security definer set search_path=public as $$
  select exists(select 1 from public.forum_topics t
    join public.forum_discussions d on d.id=t.discussion_id
    join public.forum_halls h on h.id=d.hall_id
    join public.forum_circles c on c.id=h.circle_id
    where t.id=p_id and t.status in ('published','locked') and t.is_active and t.is_visible
      and d.is_visible and h.is_visible and c.is_visible
      and public.forum_user_matches(c.access_mode,c.allowed_level_ids,c.allowed_user_ids)
      and public.forum_user_matches(h.access_mode,h.allowed_level_ids,h.allowed_user_ids)
      and public.forum_user_matches(d.access_mode,d.allowed_level_ids,d.allowed_user_ids)
      and (t.access_mode='inherit' or public.forum_user_matches(t.access_mode,t.allowed_level_ids,t.allowed_user_ids)))
    or public.forum_user_assigned_to_node('topic',p_id)
    or (exists(select 1 from public.forum_topics t where t.id=p_id)
        and (public.is_super_admin() or has_permission('forum.moderate','view')));
$$;

create or replace function public.forum_can_reply_topic(p_id uuid)
returns boolean language sql stable security definer set search_path=public as $$
  select exists(select 1 from public.forum_topics t
    join public.forum_discussions d on d.id=t.discussion_id
    join public.forum_halls h on h.id=d.hall_id
    join public.forum_circles c on c.id=h.circle_id
    where t.id=p_id and t.status='published' and t.is_active and t.is_visible
      and c.reply_enabled and h.reply_enabled and d.reply_enabled and t.reply_enabled
      and c.reply_mode<>'disabled' and h.reply_mode<>'disabled'
      and d.reply_mode<>'disabled' and t.reply_mode<>'disabled'
      and public.forum_user_matches(c.reply_mode,c.reply_level_ids,c.reply_user_ids)
      and public.forum_user_matches(h.reply_mode,h.reply_level_ids,h.reply_user_ids)
      and public.forum_user_matches(d.reply_mode,d.reply_level_ids,d.reply_user_ids)
      and (t.reply_mode='inherit' or public.forum_user_matches(t.reply_mode,t.reply_level_ids,t.reply_user_ids)))
    or public.is_super_admin();
$$;

create or replace function public.forum_can_create_topic(p_discussion_id uuid)
returns boolean language sql stable security definer set search_path=public as $$
  select auth.uid() is not null and (
    public.is_super_admin()
    or exists(select 1 from public.forum_permissions fp where fp.user_id=auth.uid() and fp.can_create_topic)
    or exists(select 1 from public.forum_staff_assignments a
      where a.user_id=auth.uid() and a.staff_role='writer'
        and exists(
          select 1 from public.forum_discussions d join public.forum_halls h on h.id=d.hall_id
          where d.id=p_discussion_id and (
            (a.scope_type='circle' and a.scope_id=h.circle_id)
            or (a.scope_type='hall' and a.scope_id=h.id)
            or (a.scope_type='discussion' and a.scope_id=d.id)
          )
        ))
  );
$$;

-- Replace broad legacy SELECT policies: visibility is now evaluated through the full hierarchy.
drop policy if exists forum_topics_read_published on public.forum_topics;
drop policy if exists guest_read_published_forum_topics on public.forum_topics;
create policy forum_topics_read_hierarchy on public.forum_topics
for select to anon,authenticated
using (public.forum_can_view_topic(id) or has_permission('forum.manage','view')
  or has_permission('forum.moderate','view')
  or public.forum_has_staff_permission('manage_topics','topic',id));

drop policy if exists forum_comments_read_published on public.forum_comments;
drop policy if exists guest_read_published_forum_comments on public.forum_comments;
create policy forum_comments_read_hierarchy on public.forum_comments
for select to anon,authenticated
using ((status='published' and public.forum_can_view_topic(topic_id))
  or has_permission('forum.manage','view') or has_permission('forum.moderate','view')
  or public.forum_has_staff_permission('manage_topics','topic',topic_id) or public.is_super_admin());

drop policy if exists forum_images_read on public.forum_topic_images;
drop policy if exists guest_read_images_of_published_topics on public.forum_topic_images;
create policy forum_images_read_hierarchy on public.forum_topic_images
for select to anon,authenticated
using (public.forum_can_view_topic(topic_id) or has_permission('forum.manage','view')
  or has_permission('forum.moderate','view')
  or public.forum_has_staff_permission('manage_topics','topic',topic_id));

-- Moderators may deactivate/reactivate, but cannot delete topics.
drop policy if exists forum_topics_admin_delete on public.forum_topics;
drop policy if exists "forum topics moderators delete" on public.forum_topics;
drop policy if exists "forum topics moderators update" on public.forum_topics;
create policy forum_topics_staff_update on public.forum_topics
for update to authenticated
using (has_permission('forum.moderate','update') or public.forum_has_staff_permission('manage_topics','topic',id) or public.forum_has_staff_permission('manage_visibility','topic',id) or public.forum_has_staff_permission('manage_reply_permissions','topic',id))
with check (has_permission('forum.moderate','update') or public.forum_has_staff_permission('manage_topics','topic',id) or public.forum_has_staff_permission('manage_visibility','topic',id) or public.forum_has_staff_permission('manage_reply_permissions','topic',id));

-- Assistant moderators receive only the explicitly granted operations.
drop policy if exists forum_comments_owner_delete on public.forum_comments;
create policy forum_comments_owner_delete on public.forum_comments
for delete to authenticated
using (user_id=auth.uid() or has_permission('forum.moderate','delete')
  or public.forum_has_staff_permission('delete_replies','topic',topic_id)
  or has_permission('forum.manage','delete') or public.is_super_admin());

-- Legacy topic insertion now requires a valid discussion and writer permission.
drop policy if exists forum_topics_create_authorized on public.forum_topics;
create policy forum_topics_create_authorized on public.forum_topics
for insert to authenticated
with check (user_id=auth.uid()
  and discussion_id is not null
  and public.forum_can_view_discussion(discussion_id)
  and public.forum_can_create_topic(discussion_id)
  and not exists(select 1 from public.profiles p where p.id=auth.uid() and p.is_suspended));

-- Replies require access to the topic and its reply policy, not merely authentication.
drop policy if exists forum_comments_owner_insert on public.forum_comments;
create policy forum_comments_owner_insert on public.forum_comments
for insert to authenticated
with check (user_id=auth.uid()
  and public.forum_can_view_topic(topic_id)
  and public.forum_can_reply_topic(topic_id)
  and not exists(select 1 from public.profiles p where p.id=auth.uid() and p.is_suspended));

-- Prevent authors from changing moderation/access fields through the broad legacy UPDATE policy.
create or replace function public.guard_forum_topic_update()
returns trigger language plpgsql security definer set search_path=public as $$
begin
  if old.user_id=auth.uid() and not public.is_super_admin()
     and not has_permission('forum.manage','update')
     and not has_permission('forum.moderate','update') then
    if new.title is distinct from old.title
       or new.body is distinct from old.body
       or new.updated_at is distinct from old.updated_at then
      new.updated_at=now();
    else
      raise exception 'اجازه تغییر این بخش‌های گپ را ندارید';
    end if;
    if new.status is distinct from old.status or new.is_visible is distinct from old.is_visible
       or new.discussion_id is distinct from old.discussion_id
       or new.access_mode is distinct from old.access_mode
       or new.allowed_level_ids is distinct from old.allowed_level_ids
       or new.allowed_user_ids is distinct from old.allowed_user_ids
       or new.is_featured is distinct from old.is_featured then
      raise exception 'نویسنده فقط می‌تواند عنوان و متن گپ خود را ویرایش کند';
    end if;
  elsif not public.is_super_admin() and not has_permission('forum.manage','update')
     and (has_permission('forum.moderate','update')
       or public.forum_has_staff_permission('manage_topics','topic',old.id)
       or public.forum_has_staff_permission('manage_visibility','topic',old.id)
       or public.forum_has_staff_permission('manage_reply_permissions','topic',old.id)) then
    if new.user_id is distinct from old.user_id or new.title is distinct from old.title
       or new.body is distinct from old.body or new.discussion_id is distinct from old.discussion_id
       or new.is_featured is distinct from old.is_featured then
      raise exception 'این مجوز اجازه ویرایش عنوان یا متن گپ را نمی‌دهد';
    end if;
    if not (has_permission('forum.moderate','update') or public.forum_has_staff_permission('manage_topics','topic',old.id))
       and (new.status is distinct from old.status) then
      raise exception 'مجوز تغییر وضعیت گپ را ندارید';
    end if;
    if not (has_permission('forum.moderate','update') or public.forum_has_staff_permission('manage_topics','topic',old.id) or public.forum_has_staff_permission('manage_visibility','topic',old.id))
       and (new.is_visible is distinct from old.is_visible or new.access_mode is distinct from old.access_mode
         or new.allowed_level_ids is distinct from old.allowed_level_ids or new.allowed_user_ids is distinct from old.allowed_user_ids) then
      raise exception 'مجوز مدیریت نمایش گپ را ندارید';
    end if;
    if not (has_permission('forum.moderate','update') or public.forum_has_staff_permission('manage_topics','topic',old.id) or public.forum_has_staff_permission('manage_reply_permissions','topic',old.id))
       and (new.reply_enabled is distinct from old.reply_enabled or new.reply_mode is distinct from old.reply_mode
         or new.reply_level_ids is distinct from old.reply_level_ids or new.reply_user_ids is distinct from old.reply_user_ids) then
      raise exception 'مجوز مدیریت پاسخ‌گویی گپ را ندارید';
    end if;
  end if;
  return new;
end;
$$;
drop trigger if exists forum_topics_update_guard on public.forum_topics;
create trigger forum_topics_update_guard before update on public.forum_topics
for each row execute function public.guard_forum_topic_update();

create or replace function public.guard_forum_comment_update()
returns trigger language plpgsql security definer set search_path=public as $$
begin
  if old.user_id=auth.uid() and not public.is_super_admin()
     and not has_permission('forum.manage','update') then
    if new.body is distinct from old.body then new.updated_at=now(); end if;
    if new.topic_id is distinct from old.topic_id or new.user_id is distinct from old.user_id
       or new.parent_id is distinct from old.parent_id or new.status is distinct from old.status then
      raise exception 'فقط متن پاسخ خود را می‌توانید ویرایش کنید';
    end if;
  end if;
  return new;
end;
$$;
drop trigger if exists forum_comments_update_guard on public.forum_comments;
create trigger forum_comments_update_guard before update on public.forum_comments
for each row execute function public.guard_forum_comment_update();

-- Moderators submit requests using a username or phone; the RPC never returns a member directory.
create or replace function public.forum_submit_manager_request(
  p_request_type text,p_identifier text,p_scope_type text,p_scope_id uuid,
  p_permissions text[],p_description text
) returns uuid language plpgsql security definer set search_path=public as $$
declare target uuid; request_id uuid; ident text; normalized text; matches_count integer;
begin
  if auth.uid() is null or not (has_permission('forum.moderate','view') or public.is_super_admin()) then
    raise exception 'دسترسی ثبت درخواست ندارید';
  end if;
  if p_request_type not in ('assistant_moderator','writer','other') then raise exception 'نوع درخواست نامعتبر است'; end if;
  if exists(select 1 from unnest(coalesce(p_permissions,'{}'::text[])) x where x not in ('manage_topics','manage_visibility','manage_reply_permissions','manage_discussions','manage_halls','review_reports','delete_replies')) then raise exception 'یکی از مجوزهای درخواستی معتبر نیست'; end if;
  if length(trim(coalesce(p_description,'')))<3 then raise exception 'شرح درخواست را کامل کنید'; end if;
  ident=trim(coalesce(p_identifier,''));
  if p_request_type<>'other' and ident='' then raise exception 'نام کاربری یا شماره تماس کاربر را وارد کنید'; end if;
  if p_request_type='assistant_moderator' and coalesce(cardinality(p_permissions),0)=0 then raise exception 'حداقل یک مجوز برای دستیار ناظر انتخاب کنید'; end if;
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
  ) values(
    auth.uid(),p_request_type,target,case when ident='' then null else ident end,
    p_scope_type,p_scope_id,coalesce(p_permissions,'{}'),trim(p_description)
  ) returning id into request_id;
  insert into public.forum_audit_log(actor_id,action,object_type,object_id,details)
  values(auth.uid(),'request_submitted','manager_request',request_id,jsonb_build_object('type',p_request_type));
  return request_id;
end;
$$;

create or replace function public.forum_review_manager_request(
  p_request_id uuid,p_decision text,p_permissions text[] default null,p_review_note text default null
) returns boolean language plpgsql security definer set search_path=public as $$
declare r public.forum_manager_requests%rowtype;
begin
  if not public.is_super_admin() then raise exception 'فقط مدیر ارشد مجاز به بررسی درخواست است'; end if;
  if p_decision not in ('approved','rejected') then raise exception 'تصمیم نامعتبر است'; end if;
  if exists(select 1 from unnest(coalesce(p_permissions,'{}'::text[])) x where x not in ('manage_topics','manage_visibility','manage_reply_permissions','manage_discussions','manage_halls','review_reports','delete_replies')) then raise exception 'مجوز انتخاب‌شده معتبر نیست'; end if;
  select * into r from public.forum_manager_requests where id=p_request_id for update;
  if not found or r.status<>'pending' then raise exception 'درخواست در دسترس نیست یا قبلاً بررسی شده است'; end if;
  if p_decision='approved' and r.request_type='assistant_moderator' and coalesce(cardinality(p_permissions),cardinality(r.requested_permissions),0)=0 then raise exception 'برای دستیار ناظر حداقل یک مجوز لازم است'; end if;
  if p_decision='approved' and r.request_type in ('assistant_moderator','writer') then
    if r.target_user_id is null or r.scope_type is null or r.scope_id is null then
      raise exception 'اطلاعات کاربر یا محدوده درخواست کامل نیست';
    end if;
    insert into public.forum_staff_assignments(user_id,staff_role,scope_type,scope_id,permissions,granted_by)
    values(r.target_user_id,
      case when r.request_type='writer' then 'writer' else 'assistant_moderator' end,
      r.scope_type,r.scope_id,
      case when r.request_type='writer' then array['create_topics']::text[] else coalesce(p_permissions,r.requested_permissions) end,
      auth.uid())
    on conflict(user_id,staff_role,scope_type,scope_id)
    do update set permissions=excluded.permissions,granted_by=auth.uid(),updated_at=now();
  end if;
  update public.forum_manager_requests set status=p_decision,reviewed_by=auth.uid(),
    review_note=p_review_note,reviewed_at=now() where id=p_request_id;
  insert into public.forum_audit_log(actor_id,action,object_type,object_id,details)
  values(auth.uid(),'request_'||p_decision,'manager_request',p_request_id,
    jsonb_build_object('target_user_id',r.target_user_id,'permissions',coalesce(p_permissions,r.requested_permissions),'note',p_review_note));
  return true;
end;
$$;

create or replace function public.forum_create_discussion_topic(
  p_discussion_id uuid,p_title text,p_body text,p_access_mode text default 'inherit',
  p_allowed_level_ids bigint[] default '{}',p_allowed_user_ids uuid[] default '{}',
  p_reply_enabled boolean default true,p_reply_mode text default 'inherit',
  p_reply_level_ids bigint[] default '{}',p_reply_user_ids uuid[] default '{}'
) returns uuid language plpgsql security definer set search_path=public as $$
declare new_id uuid;
begin
  if not public.forum_can_view_discussion(p_discussion_id) then raise exception 'به این گفتار دسترسی ندارید'; end if;
  if not public.forum_can_create_topic(p_discussion_id) then raise exception 'مجوز ایجاد گپ در این گفتار را ندارید'; end if;
  if length(trim(coalesce(p_title,'')))<3 or length(trim(coalesce(p_body,'')))=0 then raise exception 'عنوان و متن گپ الزامی است'; end if;
  if exists(select 1 from public.profiles where id=auth.uid() and is_suspended) then raise exception 'حساب شما تعلیق شده است'; end if;
  insert into public.forum_topics(user_id,title,body,discussion_id,access_mode,allowed_level_ids,allowed_user_ids,
    reply_enabled,reply_mode,reply_level_ids,reply_user_ids)
  values(auth.uid(),trim(p_title),trim(p_body),p_discussion_id,p_access_mode,coalesce(p_allowed_level_ids,'{}'),
    coalesce(p_allowed_user_ids,'{}'),p_reply_enabled,p_reply_mode,coalesce(p_reply_level_ids,'{}'),coalesce(p_reply_user_ids,'{}'))
  returning id into new_id;
  insert into public.forum_audit_log(actor_id,action,object_type,object_id)
  values(auth.uid(),'topic_created','topic',new_id);
  return new_id;
end;
$$;

create or replace function public.guard_forum_hall_update()
returns trigger language plpgsql security definer set search_path=public as $$
begin
 if public.is_super_admin() or has_permission('forum.manage','update') then return new; end if;
 if not public.forum_has_staff_permission('manage_halls','hall',old.id)
    and (new.circle_id is distinct from old.circle_id or new.slug is distinct from old.slug
      or new.title is distinct from old.title or new.description is distinct from old.description
      or new.icon is distinct from old.icon or new.sort_order is distinct from old.sort_order) then
   raise exception 'مجوز مدیریت ساختار تالار را ندارید';
 end if;
 if not (public.forum_has_staff_permission('manage_halls','hall',old.id) or public.forum_has_staff_permission('manage_visibility','hall',old.id))
    and (new.is_visible is distinct from old.is_visible or new.access_mode is distinct from old.access_mode
      or new.allowed_level_ids is distinct from old.allowed_level_ids or new.allowed_user_ids is distinct from old.allowed_user_ids) then
   raise exception 'مجوز مدیریت نمایش تالار را ندارید';
 end if;
 if not (public.forum_has_staff_permission('manage_halls','hall',old.id) or public.forum_has_staff_permission('manage_reply_permissions','hall',old.id))
    and (new.reply_enabled is distinct from old.reply_enabled or new.reply_mode is distinct from old.reply_mode
      or new.reply_level_ids is distinct from old.reply_level_ids or new.reply_user_ids is distinct from old.reply_user_ids) then
   raise exception 'مجوز مدیریت پاسخ‌گویی تالار را ندارید';
 end if;
 return new;
end; $$;
drop trigger if exists forum_halls_update_guard on public.forum_halls;
create trigger forum_halls_update_guard before update on public.forum_halls
for each row execute function public.guard_forum_hall_update();

create or replace function public.guard_forum_discussion_update()
returns trigger language plpgsql security definer set search_path=public as $$
begin
 if public.is_super_admin() or has_permission('forum.manage','update') then return new; end if;
 if not public.forum_has_staff_permission('manage_discussions','discussion',old.id)
    and (new.hall_id is distinct from old.hall_id or new.slug is distinct from old.slug
      or new.title is distinct from old.title or new.description is distinct from old.description
      or new.sort_order is distinct from old.sort_order) then
   raise exception 'مجوز مدیریت ساختار گفتار را ندارید';
 end if;
 if not (public.forum_has_staff_permission('manage_discussions','discussion',old.id) or public.forum_has_staff_permission('manage_visibility','discussion',old.id))
    and (new.is_visible is distinct from old.is_visible or new.access_mode is distinct from old.access_mode
      or new.allowed_level_ids is distinct from old.allowed_level_ids or new.allowed_user_ids is distinct from old.allowed_user_ids) then
   raise exception 'مجوز مدیریت نمایش گفتار را ندارید';
 end if;
 if not (public.forum_has_staff_permission('manage_discussions','discussion',old.id) or public.forum_has_staff_permission('manage_reply_permissions','discussion',old.id))
    and (new.reply_enabled is distinct from old.reply_enabled or new.reply_mode is distinct from old.reply_mode
      or new.reply_level_ids is distinct from old.reply_level_ids or new.reply_user_ids is distinct from old.reply_user_ids) then
   raise exception 'مجوز مدیریت پاسخ‌گویی گفتار را ندارید';
 end if;
 return new;
end; $$;
drop trigger if exists forum_discussions_update_guard on public.forum_discussions;
create trigger forum_discussions_update_guard before update on public.forum_discussions
for each row execute function public.guard_forum_discussion_update();

create or replace function public.forum_delete_topic(p_topic_id uuid)
returns boolean language plpgsql security definer set search_path=public as $$
begin
 if not public.is_super_admin() then
   raise exception 'فقط مدیر ارشد مجاز به حذف کامل گپ است';
 end if;
 if not exists(select 1 from public.forum_topics where id=p_topic_id) then return false; end if;
 delete from public.forum_comments where topic_id=p_topic_id;
 delete from public.forum_topic_images where topic_id=p_topic_id;
 delete from public.forum_topics where id=p_topic_id;
 return true;
end;
$$;

alter table public.forum_reports enable row level security;
grant select,insert,update on public.forum_reports to authenticated;
drop policy if exists forum_reports_read_related on public.forum_reports;
create policy forum_reports_read_related on public.forum_reports for select to authenticated
using (reporter_id=auth.uid() or public.is_super_admin()
  or public.forum_has_staff_permission('review_reports','topic',topic_id));
drop policy if exists forum_reports_insert_self on public.forum_reports;
create policy forum_reports_insert_self on public.forum_reports for insert to authenticated
with check (reporter_id=auth.uid()
  and public.forum_can_view_topic(topic_id)
  and ((target_type='topic' and target_id=topic_id)
    or (target_type='comment' and exists(select 1 from public.forum_comments c where c.id=target_id and c.topic_id=topic_id))));
drop policy if exists forum_reports_review_update on public.forum_reports;
create policy forum_reports_review_update on public.forum_reports for update to authenticated
using (public.is_super_admin() or public.forum_has_staff_permission('review_reports','topic',topic_id))
with check (public.is_super_admin() or public.forum_has_staff_permission('review_reports','topic',topic_id));
drop trigger if exists forum_audit_reports on public.forum_reports;
create trigger forum_audit_reports after insert or update or delete on public.forum_reports
for each row execute function public.audit_forum_change();

-- RLS for the new hierarchy and request/assignment data.
alter table public.forum_circles enable row level security;
alter table public.forum_halls enable row level security;
alter table public.forum_discussions enable row level security;
alter table public.forum_staff_assignments enable row level security;
alter table public.forum_manager_requests enable row level security;
alter table public.forum_audit_log enable row level security;

grant select on public.forum_circles,public.forum_halls,public.forum_discussions to anon,authenticated;
grant insert,update,delete on public.forum_circles,public.forum_halls,public.forum_discussions to authenticated;
grant select,update,delete on public.forum_staff_assignments,public.forum_manager_requests to authenticated;
revoke insert on public.forum_manager_requests from authenticated;
revoke all on public.forum_audit_log from anon,authenticated;
grant select on public.forum_audit_log to authenticated;
revoke all on sequence public.forum_audit_log_id_seq from anon,authenticated;

drop policy if exists forum_circles_read on public.forum_circles;
create policy forum_circles_read on public.forum_circles for select to anon,authenticated
using (public.forum_can_view_circle(id) or public.forum_has_staff_permission('manage_halls','circle',id) or public.forum_has_staff_permission('manage_visibility','circle',id) or public.forum_has_staff_permission('manage_topics','circle',id) or public.forum_has_staff_permission('manage_reply_permissions','circle',id) or public.forum_has_staff_permission('review_reports','circle',id));
drop policy if exists forum_circles_manage on public.forum_circles;
create policy forum_circles_manage on public.forum_circles for all to authenticated
using (public.is_super_admin()) with check (public.is_super_admin());

drop policy if exists forum_halls_read on public.forum_halls;
create policy forum_halls_read on public.forum_halls for select to anon,authenticated
using (public.forum_can_view_hall(id) or public.forum_has_staff_permission('manage_halls','hall',id) or public.forum_has_staff_permission('manage_visibility','hall',id) or public.forum_has_staff_permission('manage_discussions','hall',id));
drop policy if exists forum_halls_manage on public.forum_halls;
create policy forum_halls_manage on public.forum_halls for all to authenticated
using (public.is_super_admin()) with check (public.is_super_admin());
drop policy if exists forum_halls_assistant_update on public.forum_halls;
create policy forum_halls_assistant_update on public.forum_halls for update to authenticated
using (public.forum_has_staff_permission('manage_halls','hall',id) or public.forum_has_staff_permission('manage_visibility','hall',id) or public.forum_has_staff_permission('manage_reply_permissions','hall',id))
with check (public.forum_has_staff_permission('manage_halls','hall',id) or public.forum_has_staff_permission('manage_visibility','hall',id) or public.forum_has_staff_permission('manage_reply_permissions','hall',id));
drop policy if exists forum_halls_assistant_insert on public.forum_halls;
create policy forum_halls_assistant_insert on public.forum_halls for insert to authenticated
with check (public.forum_has_staff_permission('manage_halls','circle',circle_id));
drop policy if exists forum_halls_assistant_delete on public.forum_halls;
create policy forum_halls_assistant_delete on public.forum_halls for delete to authenticated
using (public.forum_has_staff_permission('manage_halls','hall',id));

drop policy if exists forum_discussions_read on public.forum_discussions;
create policy forum_discussions_read on public.forum_discussions for select to anon,authenticated
using (public.forum_can_view_discussion(id) or public.forum_has_staff_permission('manage_discussions','discussion',id) or public.forum_has_staff_permission('manage_visibility','discussion',id));
drop policy if exists forum_discussions_manage on public.forum_discussions;
create policy forum_discussions_manage on public.forum_discussions for all to authenticated
using (public.is_super_admin()) with check (public.is_super_admin());
drop policy if exists forum_discussions_assistant_update on public.forum_discussions;
create policy forum_discussions_assistant_update on public.forum_discussions for update to authenticated
using (public.forum_has_staff_permission('manage_discussions','discussion',id) or public.forum_has_staff_permission('manage_visibility','discussion',id) or public.forum_has_staff_permission('manage_reply_permissions','discussion',id))
with check (public.forum_has_staff_permission('manage_discussions','discussion',id) or public.forum_has_staff_permission('manage_visibility','discussion',id) or public.forum_has_staff_permission('manage_reply_permissions','discussion',id));
drop policy if exists forum_discussions_assistant_insert on public.forum_discussions;
create policy forum_discussions_assistant_insert on public.forum_discussions for insert to authenticated
with check (public.forum_has_staff_permission('manage_discussions','hall',hall_id));
drop policy if exists forum_discussions_assistant_delete on public.forum_discussions;
create policy forum_discussions_assistant_delete on public.forum_discussions for delete to authenticated
using (public.forum_has_staff_permission('manage_discussions','discussion',id));

drop policy if exists forum_staff_read_self_admin on public.forum_staff_assignments;
create policy forum_staff_read_self_admin on public.forum_staff_assignments for select to authenticated
using (user_id=auth.uid() or public.is_super_admin());
drop policy if exists forum_staff_admin_all on public.forum_staff_assignments;
create policy forum_staff_admin_all on public.forum_staff_assignments for all to authenticated
using (public.is_super_admin()) with check (public.is_super_admin());

drop policy if exists forum_requests_moderator_read on public.forum_manager_requests;
create policy forum_requests_moderator_read on public.forum_manager_requests for select to authenticated
using (public.is_super_admin() or requester_id=auth.uid());
drop policy if exists forum_requests_moderator_insert on public.forum_manager_requests;
create policy forum_requests_moderator_insert on public.forum_manager_requests for insert to authenticated
with check (requester_id=auth.uid() and (has_permission('forum.moderate','view') or public.is_super_admin()));
drop policy if exists forum_requests_super_admin_update on public.forum_manager_requests;
create policy forum_requests_super_admin_update on public.forum_manager_requests for update to authenticated
using (public.is_super_admin()) with check (public.is_super_admin());

drop policy if exists forum_audit_super_admin_read on public.forum_audit_log;
create policy forum_audit_super_admin_read on public.forum_audit_log for select to authenticated
using (public.is_super_admin());
drop policy if exists forum_audit_insert_actor on public.forum_audit_log;

grant execute on function public.forum_is_manager() to anon,authenticated;
grant execute on function public.forum_has_staff_permission(text,text,uuid) to authenticated;
grant execute on function public.forum_user_matches(text,bigint[],uuid[]) to anon,authenticated;
grant execute on function public.forum_user_assigned_to_node(text,uuid) to authenticated;
grant execute on function public.forum_can_view_circle(uuid) to anon,authenticated;
grant execute on function public.forum_can_view_hall(uuid) to anon,authenticated;
grant execute on function public.forum_can_view_discussion(uuid) to anon,authenticated;
grant execute on function public.forum_can_view_topic(uuid) to anon,authenticated;
grant execute on function public.forum_can_reply_topic(uuid) to authenticated;
grant execute on function public.forum_can_create_topic(uuid) to authenticated;
grant execute on function public.forum_submit_manager_request(text,text,text,uuid,text[],text) to authenticated;
grant execute on function public.forum_review_manager_request(uuid,text,text[],text) to authenticated;
grant execute on function public.forum_create_discussion_topic(uuid,text,text,text,bigint[],uuid[],boolean,text,bigint[],uuid[]) to authenticated;
grant execute on function public.forum_delete_topic(uuid) to authenticated;

commit;
