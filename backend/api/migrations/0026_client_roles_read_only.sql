-- Clients talk to Supabase for sign-in only. Every table read and write goes
-- through the API, which uses the service role. Until now any signed-in user
-- could PATCH /rest/v1/profiles and set their own plan, subscription status,
-- Stripe customer id, AI quota or Ollama URL, skipping the API's checks.
-- RLS policies stay as they are; without write privileges they only allow reads.

revoke insert, update, delete, truncate, references, trigger
  on all tables in schema public from anon, authenticated;

alter default privileges in schema public
  revoke insert, update, delete, truncate, references, trigger
  on tables from anon, authenticated;

-- Trigger functions: Postgres doesn't check EXECUTE when a trigger fires.
revoke execute on function public.assign_referral_code() from public, anon, authenticated;
revoke execute on function public.handle_new_user() from public, anon, authenticated;
revoke execute on function public.reject_reserved_handle() from public, anon, authenticated;
