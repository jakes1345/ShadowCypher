-- Recovery code hashes move out of user metadata into a table only the API
-- can read.
--
-- In auth.users.raw_user_meta_data the hashes had two problems:
--   * Supabase copies user_metadata into every access token, so anyone who
--     saw a user's token saw the hashes. The codes are 48-bit and the hashes
--     plain SHA-256, so they could be brute-forced offline.
--   * A signed-in user can rewrite their own metadata, so a stolen session
--     could plant recovery codes it knows and keep the account.
--
-- The web app still sends the hashes in sign-up metadata. A trigger moves
-- them into public.recovery_codes as the account is created and strips the
-- key from the metadata, so neither the row, the token, nor the sign-up
-- webhook ever carries them. Any later attempt to set them through metadata
-- is dropped.

create table if not exists public.recovery_codes (
  user_id    uuid not null,
  code_hash  text not null check (code_hash ~ '^[0-9a-f]{64}$'),
  created_at timestamptz not null default now(),
  primary key (user_id, code_hash)
);

-- RLS on with no policies: no access for anon or signed-in users.
alter table public.recovery_codes enable row level security;
revoke all on public.recovery_codes from public, anon, authenticated;
grant select, insert, delete on public.recovery_codes to service_role;

create or replace function public.take_recovery_codes()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.raw_user_meta_data ? 'recovery_codes' then
    -- Only at sign-up: a user editing their own metadata later must not be
    -- able to add codes.
    if tg_op = 'INSERT' and jsonb_typeof(new.raw_user_meta_data->'recovery_codes') = 'array' then
      insert into public.recovery_codes (user_id, code_hash)
      select new.id, lower(h)
        from jsonb_array_elements_text(new.raw_user_meta_data->'recovery_codes') as h
       where h ~* '^[0-9a-f]{64}$'
       limit 8
      on conflict do nothing;
    end if;
    new.raw_user_meta_data := new.raw_user_meta_data - 'recovery_codes';
  end if;
  return new;
end;
$$;

drop trigger if exists take_recovery_codes on auth.users;
create trigger take_recovery_codes
  before insert or update of raw_user_meta_data on auth.users
  for each row execute function public.take_recovery_codes();

create or replace function public.drop_recovery_codes()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from public.recovery_codes where user_id = old.id;
  return old;
end;
$$;

drop trigger if exists drop_recovery_codes on auth.users;
create trigger drop_recovery_codes
  after delete on auth.users
  for each row execute function public.drop_recovery_codes();

revoke execute on function public.take_recovery_codes() from public, anon, authenticated;
revoke execute on function public.drop_recovery_codes() from public, anon, authenticated;

-- Existing accounts: copy their hashes over, then strip them from metadata.
insert into public.recovery_codes (user_id, code_hash)
select u.id, lower(h)
  from auth.users u,
       jsonb_array_elements_text(u.raw_user_meta_data->'recovery_codes') as h
 where jsonb_typeof(u.raw_user_meta_data->'recovery_codes') = 'array'
   and h ~* '^[0-9a-f]{64}$'
on conflict do nothing;

update auth.users
   set raw_user_meta_data = raw_user_meta_data - 'recovery_codes'
 where raw_user_meta_data ? 'recovery_codes';

-- public.consume_recovery_code (0027) worked on the metadata. The API no
-- longer calls it; it stays until the API that does is no longer deployed,
-- and a later migration drops it.
