-- Remove legacy unscoped moderation DELETE policies left from the original forum.
begin;

drop policy if exists "forum comments moderators delete" on public.forum_comments;
drop policy if exists forum_comments_admin_delete on public.forum_comments;
drop policy if exists forum_topic_images_admin_delete on public.forum_topic_images;
drop policy if exists forum_images_admin_delete on public.forum_topic_images;

create policy forum_topic_images_super_admin_delete on public.forum_topic_images
for delete to authenticated using (public.is_super_admin());

-- Ensure topic deletion remains super-admin only, including direct table requests.
drop policy if exists forum_topics_admin_delete on public.forum_topics;
drop policy if exists "forum topics moderators delete" on public.forum_topics;
create policy forum_topics_super_admin_delete on public.forum_topics
for delete to authenticated using (public.is_super_admin());

commit;
