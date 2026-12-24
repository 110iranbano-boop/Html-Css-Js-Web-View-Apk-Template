-- Section-specific help articles with optional image uploads.
create table if not exists public.section_guides (
  id uuid primary key default gen_random_uuid(),
  section_key text not null check (section_key in (
    'home','cafe','library','loans','events','forum','store',
    'cart','account','mine','notifs','admin'
  )),
  audience text not null default 'user' check (audience in ('user','admin')),
  title text not null check (length(trim(title)) between 1 and 160),
  body text not null check (length(trim(body)) > 0),
  image_paths text[] not null default '{}'::text[],
  sort_order integer not null default 0,
  is_published boolean not null default false,
  created_by uuid references auth.users(id) on delete set null,
  updated_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists section_guides_lookup_idx
  on public.section_guides(section_key,audience,is_published,sort_order,created_at);

create or replace function public.can_manage_section_guides(p_section_key text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select
    exists (
      select 1 from public.user_roles
      where user_id=auth.uid() and role='super_admin'
    )
    or exists (
      select 1
      from public.admin_permissions ap
      where ap.user_id=auth.uid()
        and ap.permission_key=case p_section_key
          when 'library' then 'library.manage'
          when 'loans' then 'library.manage'
          when 'forum' then 'forum.moderate'
          when 'events' then 'events.manage'
          when 'cafe' then 'cafe.manage'
          when 'store' then 'store.manage'
          when 'account' then 'users.manage'
          when 'cart' then 'users.manage'
          when 'mine' then 'users.manage'
          when 'notifs' then 'users.manage'
          else ''
        end
        and ap.can_view=true
    );
$$;

grant execute on function public.can_manage_section_guides(text) to anon, authenticated;

alter table public.section_guides enable row level security;

grant select on public.section_guides to anon, authenticated;
grant insert, update, delete on public.section_guides to authenticated;

drop policy if exists section_guides_read_published on public.section_guides;
create policy section_guides_read_published
  on public.section_guides for select to anon, authenticated
  using (is_published=true or public.can_manage_section_guides(section_key));

drop policy if exists section_guides_insert_manager on public.section_guides;
create policy section_guides_insert_manager
  on public.section_guides for insert to authenticated
  with check (
    public.can_manage_section_guides(section_key)
    and (created_by is null or created_by=auth.uid())
  );

drop policy if exists section_guides_update_manager on public.section_guides;
create policy section_guides_update_manager
  on public.section_guides for update to authenticated
  using (public.can_manage_section_guides(section_key))
  with check (public.can_manage_section_guides(section_key));

drop policy if exists section_guides_delete_manager on public.section_guides;
create policy section_guides_delete_manager
  on public.section_guides for delete to authenticated
  using (public.can_manage_section_guides(section_key));

insert into storage.buckets (id,name,public,file_size_limit,allowed_mime_types)
values (
  'section-guide-images',
  'section-guide-images',
  true,
  5242880,
  array['image/jpeg','image/png','image/webp']::text[]
)
on conflict (id) do update set
  public=true,
  file_size_limit=5242880,
  allowed_mime_types=array['image/jpeg','image/png','image/webp']::text[];

drop policy if exists section_guide_images_public_read on storage.objects;
create policy section_guide_images_public_read
  on storage.objects for select to public
  using (bucket_id='section-guide-images');

drop policy if exists section_guide_images_manager_insert on storage.objects;
create policy section_guide_images_manager_insert
  on storage.objects for insert to authenticated
  with check (
    bucket_id='section-guide-images'
    and split_part(name,'/',2)=auth.uid()::text
    and public.can_manage_section_guides(split_part(name,'/',1))
  );

drop policy if exists section_guide_images_manager_update on storage.objects;
create policy section_guide_images_manager_update
  on storage.objects for update to authenticated
  using (
    bucket_id='section-guide-images'
    and split_part(name,'/',2)=auth.uid()::text
    and public.can_manage_section_guides(split_part(name,'/',1))
  )
  with check (
    bucket_id='section-guide-images'
    and split_part(name,'/',2)=auth.uid()::text
    and public.can_manage_section_guides(split_part(name,'/',1))
  );

drop policy if exists section_guide_images_manager_delete on storage.objects;
create policy section_guide_images_manager_delete
  on storage.objects for delete to authenticated
  using (
    bucket_id='section-guide-images'
    and split_part(name,'/',2)=auth.uid()::text
    and public.can_manage_section_guides(split_part(name,'/',1))
  );

-- Initial editable help content for the main user-facing sections.
with seed(section_key,audience,title,body,sort_order) as (
  values
    ('home','user','شروع کار با کافه‌کتاب سیمرغ','از نوار پایین صفحه یا منوی «بیشتر» بخش موردنظر را انتخاب کنید. برای مشاهده راهنمای هر بخش، دکمه «راهنما» در بالای صفحه را بزنید. برای ثبت درخواست‌ها و استفاده از امکانات اختصاصی، وارد حساب کاربری شوید.',10),
    ('cafe','user','مشاهده منوی کافه','در بخش کافه می‌توانید دسته‌بندی‌ها و خوراکی‌های ثبت‌شده را مشاهده کنید. برای دیدن موارد یک دسته، همان دسته را انتخاب کنید. این بخش در حال حاضر برای نمایش منو است و سفارش‌گیری از داخل آن فعال نیست.',10),
    ('library','user','استفاده از کتابخانه','کتابخانه سه بخش دارد: فروش کتاب، امانت کتاب و دورهمی هفتگی کتاب. در بخش فروش می‌توانید مشخصات کتاب را ببینید و درخواست خرید ثبت کنید. در بخش امانت، کتاب‌های موجود و شرایط درخواست را بررسی کنید. همچنین می‌توانید کتاب شخصی خود را برای امانت معرفی کنید تا مدیر بررسی کند.',10),
    ('events','user','مشاهده و ثبت‌نام رویدادها','رویداد موردنظر را انتخاب و جزئیات، زمان، مکان و قوانین آن را بررسی کنید. اگر ثبت‌نام باز باشد، با ورود به حساب کاربری می‌توانید فرم ثبت‌نام را تکمیل کنید. وضعیت ثبت‌نام و اطلاعیه‌های مربوط را از حساب کاربری و اعلان‌ها پیگیری کنید.',10),
    ('forum','user','گفت‌وگو در تالار','تاپیک‌های منتشرشده را مطالعه کنید و برای دیدن پاسخ‌ها، دکمه «نمایش پاسخ‌ها» را بزنید. برای ثبت پاسخ یا ایجاد تاپیک جدید باید وارد حساب کاربری شوید و مجوز لازم را داشته باشید. گفتگوها باید مطابق قوانین و با رعایت احترام انجام شوند.',10),
    ('store','user','خرید از فروشگاه سیمرغ','ابتدا دسته‌بندی موردنظر را انتخاب کنید، سپس محصول را باز کنید تا جزئیات، توضیحات، قیمت و وضعیت موجودی را ببینید. تصویر محصول با انتخاب آن بزرگ می‌شود. برای ثبت درخواست خرید، محصول را به سبد خرید اضافه و درخواست را از سبد ثبت کنید؛ پرداخت آنلاین در این مرحله انجام نمی‌شود.',10),
    ('cart','user','ثبت درخواست خرید','اقلام انتخاب‌شده از کتابخانه و فروشگاه هنری در یک سبد مشترک نمایش داده می‌شوند. تعداد یا اقلام را بررسی کنید، اطلاعات تماس را تکمیل کنید و درخواست خرید را ثبت کنید. ثبت درخواست به معنی پرداخت آنلاین نیست؛ مدیریت برای هماهنگی با شما تماس می‌گیرد.',10),
    ('account','user','حساب کاربری و عضویت','در حساب کاربری می‌توانید اطلاعات نمایه، وضعیت عضویت، مسیر پیشرفت، امتیازها و سوابق خود را مشاهده کنید. برای ویرایش اطلاعات یا تغییر رمز عبور از تنظیمات حساب استفاده کنید. برخی امکانات فقط پس از ورود به حساب در دسترس هستند.',10),
    ('mine','user','پیگیری درخواست‌های من','در این بخش درخواست‌های خرید، امانت و پیشنهاد کتاب و وضعیت رسیدگی به آن‌ها نمایش داده می‌شوند. اگر درخواست هنوز بررسی نشده باشد، وضعیت انتظار را می‌بینید؛ نتیجه بررسی و توضیحات مدیر نیز در همین بخش قابل پیگیری است.',10),
    ('notifs','user','اعلان‌ها','اعلان‌ها برای اطلاع‌رسانی درباره وضعیت درخواست‌ها و رویدادهای مرتبط با حساب شما هستند. اعلان‌های خوانده‌نشده را باز کنید تا جزئیات آن‌ها را ببینید و در صورت وجود لینک یا اقدام مرتبط، از همان اعلان ادامه دهید.',10),
    ('admin','admin','راهنمای عمومی پنل مدیریت','از داشبورد پنل مدیریت، گروه مرتبط با مسئولیت خود را انتخاب کنید. دسترسی هر بخش بر اساس مجوز حساب شما کنترل می‌شود. در هر گروه می‌توانید ابزارهای مدیریتی همان بخش و راهنماهای اختصاصی آن را مشاهده کنید. تغییرات محتوای راهنما پس از انتشار برای مخاطب مربوط نمایش داده می‌شود.',10),
    ('library','admin','مدیریت کتابخانه','از گروه مدیریت کتابخانه، فهرست کتاب‌ها، موضوعات، کتاب‌های معرفی‌شده اعضا و کتاب‌های دورهمی را مدیریت کنید. درخواست‌های امانت و پیشنهادهای کتاب در گروه «درخواست‌ها و امانت» قرار دارند. پیش از تأیید یا رد هر درخواست، اطلاعات عضو و جزئیات درخواست را بررسی کنید.',10),
    ('loans','admin','رسیدگی به درخواست‌ها و امانت','در این بخش درخواست‌های خرید یا امانت کتاب، امانت‌های فعال، تمدیدها و پرونده‌های دیرکرد را بررسی کنید. نتیجه تصمیم و توضیحات لازم را در همان پرونده ثبت کنید تا عضو بتواند وضعیت را پیگیری کند.',10),
    ('cafe','admin','مدیریت کافه','در گروه مدیریت کافه می‌توانید منو و دسته‌بندی‌های کافه را ثبت یا ویرایش کنید. عنوان، توضیحات، تصویر، قیمت و ترتیب نمایش را با دقت تنظیم کنید؛ موارد غیرفعال در فهرست عمومی نمایش داده نمی‌شوند.',10),
    ('store','admin','مدیریت فروشگاه','در گروه مدیریت فروشگاه، محصولات، دسته‌بندی‌ها و درخواست‌های خرید را مدیریت کنید. برای هر محصول عنوان، توضیحات، تصویر، قیمت و وضعیت موجودی را به‌روز نگه دارید. درخواست‌های ثبت‌شده را بررسی و وضعیت و پیام مربوط به خریدار را ثبت کنید.',10),
    ('events','admin','مدیریت رویدادها','رویدادها را با عنوان، توضیحات، زمان، مکان، ظرفیت و قوانین ثبت کنید. برای رویدادهای زمان‌دار، وضعیت باز یا بسته بودن ثبت‌نام را کنترل کنید و فهرست ثبت‌نام‌ها و حضور شرکت‌کنندگان را بررسی کنید.',10),
    ('forum','admin','مدیریت تالار','در گروه مدیریت تالار، محتوای منتشرشده را بررسی و در صورت لزوم تاپیک‌های مغایر با ضوابط را پنهان کنید. برای مدیریت امتیاز و خدمات تالار از بخش مربوط به امتیاز و خدمات همان گروه استفاده کنید.',10),
    ('account','admin','مدیریت کاربران و حساب‌ها','در بخش مدیریت کاربران، اطلاعات عضویت، نقش‌ها و دسترسی‌ها را فقط در محدوده مجوز خود بررسی کنید. تغییر نقش یا دسترسی می‌تواند بر امکانات در دسترس عضو اثر بگذارد؛ پیش از ذخیره، شناسه و مشخصات عضو را کنترل کنید.',10)
)
insert into public.section_guides(section_key,audience,title,body,sort_order,is_published)
select s.section_key,s.audience,s.title,s.body,s.sort_order,true
from seed s
where not exists (
  select 1 from public.section_guides g
  where g.section_key=s.section_key and g.audience=s.audience and g.title=s.title
);
