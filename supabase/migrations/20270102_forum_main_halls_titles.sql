-- Rename the visible top-level forum containers as actual halls.
-- Legacy internal grouping tables remain intact to preserve topic relations and permissions.
begin;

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

commit;
