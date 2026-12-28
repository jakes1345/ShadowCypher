-- End-to-end encrypted chat.
--
-- An encrypted message is stored as an envelope: {"v":2,"pgp":"<base64>"}
-- for messages encrypted to the room's members' OpenPGP keys, or
-- {"v":1,"ct":...,"nonce":...} for a shared room password. Either is larger
-- than the text inside it, so the 2000-character limit cut long encrypted
-- messages short and made them impossible to decrypt.
--
-- The API still limits typed text to 2000 characters and checks the shape of
-- every envelope; the table only needs room for the envelope.

alter table public.chat_messages drop constraint if exists chat_messages_content_check;
alter table public.chat_messages
  add constraint chat_messages_content_check
  check (char_length(content) between 1 and 16000);
