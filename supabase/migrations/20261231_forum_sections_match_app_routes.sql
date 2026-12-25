-- Align the "sections" circle with the actual page routes exposed by index.html.
begin;

update public.forum_halls
set slug='art',title='فروشگاه',description='گفت‌وگوهای مرتبط با فروشگاه سیمرغ'
where circle_id=(select id from public.forum_circles where slug='sections')
  and slug='store';

insert into public.forum_halls(circle_id,slug,title,description,sort_order)
select c.id,'admin','پنل مدیریت','موضوعات مرتبط با مدیریت سامانه و هماهنگی مدیران',120
from public.forum_circles c where c.slug='sections'
on conflict(circle_id,slug) do update
set title=excluded.title,description=excluded.description,sort_order=excluded.sort_order;

update public.forum_halls
set title='محفل گفت‌وگو',description='موضوعات مرتبط با محفل گفت‌وگو'
where circle_id=(select id from public.forum_circles where slug='sections')
  and slug='forum';

commit;
