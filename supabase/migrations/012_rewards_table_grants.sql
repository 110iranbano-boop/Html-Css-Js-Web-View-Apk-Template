-- Restore the missing table-level privileges for the rewards catalog.
-- Row Level Security remains enabled and continues to restrict which
-- authenticated users may read or manage reward records.
begin;

grant select, insert, update, delete
on table public.rewards
to authenticated;

commit;
