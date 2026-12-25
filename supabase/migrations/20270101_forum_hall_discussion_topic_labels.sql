-- Align visible forum terminology with the three-level content hierarchy:
-- محفل گفت‌وگو → تالار → گفتار → گپ
-- forum_circles remains the internal top-level container; the legacy
-- "sections" container is reserved for application routes and is hidden in forum UI.

begin;

-- This is a controlled data-label migration. Bypass the staff-level update guard
-- only for the discussion-title normalization below, then restore it in the same transaction.
ALTER TABLE public.forum_discussions DISABLE TRIGGER forum_discussions_update_guard;

update public.forum_circles
set title = case slug
  when 'library' then 'تالار کتابخانه'
  when 'general' then 'تالار عمومی'
  when 'bookkeepers' then 'تالار کتابیاران'
  when 'managers' then 'تالار مدیران'
  when 'local' then 'تالار بومی'
  else title
end
where slug in ('library','general','bookkeepers','managers','local');

-- Rename only untouched default discussions. Custom discussion titles are preserved.
update public.forum_discussions d
set title = case h.slug
  when 'weekly-meetup' then 'گفتار دورهمی هفتگی'
  when 'reviews' then 'گفتار نقد و بررسی کتاب‌ها'
  when 'literature' then 'گفتار ادبیات'
  when 'history-culture' then 'گفتار تاریخ و فرهنگ'
  when 'politics-society' then 'گفتار سیاسی و اجتماعی'
  when 'fun' then 'گفتار سرگرمی'
  when 'chat' then 'گفتار گفت‌وگوی آزاد'
  when 'history' then 'گفتار تاریخ و میراث بومی'
  when 'people' then 'گفتار شخصیت‌ها و مفاخر'
  when 'city-events' then 'گفتار رویدادهای شهری'
  when 'bookkeepers-chat' then 'گفتار گفت‌وگوی کتابیاران'
  when 'managers-chat' then 'گفتار گفت‌وگوی مدیران'
  else d.title
end
from public.forum_halls h
where d.hall_id = h.id
  and d.slug = 'general'
  and d.title = 'گفتار عمومی'
  and h.slug in (
    'weekly-meetup','reviews','literature','history-culture',
    'politics-society','fun','chat','history','people',
    'city-events','bookkeepers-chat','managers-chat'
  );

ALTER TABLE public.forum_discussions ENABLE TRIGGER forum_discussions_update_guard;

commit;
