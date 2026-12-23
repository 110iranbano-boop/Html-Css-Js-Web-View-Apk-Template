-- Public, read-only access for guest visitors.
-- Run once in Supabase SQL Editor after deploying the guest-mode frontend.
-- These policies grant SELECT only to anon; all INSERT/UPDATE/DELETE operations
-- remain unavailable to guests. Existing authenticated policies are preserved.

ALTER TABLE public.cafe_categories ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS guest_read_active_cafe_categories ON public.cafe_categories;
CREATE POLICY guest_read_active_cafe_categories
  ON public.cafe_categories FOR SELECT TO anon
  USING (is_active = true);
GRANT SELECT ON public.cafe_categories TO anon;

ALTER TABLE public.cafe_products ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS guest_read_available_cafe_products ON public.cafe_products;
CREATE POLICY guest_read_available_cafe_products
  ON public.cafe_products FOR SELECT TO anon
  USING (is_available = true);
GRANT SELECT ON public.cafe_products TO anon;

ALTER TABLE public.book_categories ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS guest_read_active_book_categories ON public.book_categories;
CREATE POLICY guest_read_active_book_categories
  ON public.book_categories FOR SELECT TO anon
  USING (is_active = true);
GRANT SELECT ON public.book_categories TO anon;

ALTER TABLE public.books ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS guest_read_active_books ON public.books;
CREATE POLICY guest_read_active_books
  ON public.books FOR SELECT TO anon
  USING (is_active = true);
GRANT SELECT ON public.books TO anon;

ALTER TABLE public.store_categories ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS guest_read_active_store_categories ON public.store_categories;
CREATE POLICY guest_read_active_store_categories
  ON public.store_categories FOR SELECT TO anon
  USING (is_active = true);
GRANT SELECT ON public.store_categories TO anon;

ALTER TABLE public.store_products ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS guest_read_available_store_products ON public.store_products;
CREATE POLICY guest_read_available_store_products
  ON public.store_products FOR SELECT TO anon
  USING (is_available = true);
GRANT SELECT ON public.store_products TO anon;

ALTER TABLE public.events ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS guest_read_published_events ON public.events;
CREATE POLICY guest_read_published_events
  ON public.events FOR SELECT TO anon
  USING (status = 'published');
GRANT SELECT ON public.events TO anon;

ALTER TABLE public.forum_topics ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS guest_read_published_forum_topics ON public.forum_topics;
CREATE POLICY guest_read_published_forum_topics
  ON public.forum_topics FOR SELECT TO anon
  USING (status = 'published');
GRANT SELECT ON public.forum_topics TO anon;

ALTER TABLE public.forum_comments ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS guest_read_published_forum_comments ON public.forum_comments;
CREATE POLICY guest_read_published_forum_comments
  ON public.forum_comments FOR SELECT TO anon
  USING (status = 'published');
GRANT SELECT ON public.forum_comments TO anon;

ALTER TABLE public.forum_topic_images ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS guest_read_images_of_published_topics ON public.forum_topic_images;
CREATE POLICY guest_read_images_of_published_topics
  ON public.forum_topic_images FOR SELECT TO anon
  USING (
    EXISTS (
      SELECT 1
      FROM public.forum_topics t
      WHERE t.id = forum_topic_images.topic_id
        AND t.status = 'published'
    )
  );
GRANT SELECT ON public.forum_topic_images TO anon;

-- This view is designed to expose only public forum profile fields.
GRANT SELECT ON public.forum_public_profiles TO anon;
