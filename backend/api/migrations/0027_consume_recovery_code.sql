-- Single-use account recovery codes.
--
-- Recovery code hashes live in auth.users.raw_user_meta_data->'recovery_codes'.
-- POST /v1/auth/recover used to read the list, drop the used hash and write the
-- whole metadata back. Two requests with the same code could both read the old
-- list and both succeed, and the write could overwrite other metadata changes.
--
-- This removes one hash in a single UPDATE. The row lock makes a second,
-- concurrent call with the same hash wait, re-check the WHERE clause against
-- the updated row and match nothing, so it returns false. The API calls it
-- only after it has a working session for the user, so a failure earlier on
-- leaves the code unused.

create or replace function public.consume_recovery_code(p_user_id uuid, p_code_hash text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  changed integer;
begin
  update auth.users
     set raw_user_meta_data = jsonb_set(
           raw_user_meta_data,
           '{recovery_codes}',
           coalesce(
             (select jsonb_agg(h)
                from jsonb_array_elements_text(raw_user_meta_data->'recovery_codes') as h
               where h <> p_code_hash),
             '[]'::jsonb)),
         updated_at = now()
   where id = p_user_id
     and jsonb_typeof(raw_user_meta_data->'recovery_codes') = 'array'
     and raw_user_meta_data->'recovery_codes' ? p_code_hash;
  get diagnostics changed = row_count;
  return changed = 1;
end;
$$;

-- Only the API (service role) may call it.
revoke execute on function public.consume_recovery_code(uuid, text) from public, anon, authenticated;
grant execute on function public.consume_recovery_code(uuid, text) to service_role;
