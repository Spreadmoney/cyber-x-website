-- Website messages: let CYBER X Admin pick them up and close them (11 Dec 2026).
--
-- The team signs in with CYBER X Admin's own accounts (M19, admin_accounts),
-- not with customer profiles. The website's messages table (W7) still asked
-- for whoever picked up or closed a message to be a customer profile, so the
-- database refused every real admin ("is not present in table profiles"):
-- found when the inbox was built, before anyone had used it. M19 dropped the
-- same rule from every older team record; this does the same here.
--
-- Who acted is still recorded (picked_by, done_by: the admin's id) and in
-- the audit log.

alter table web.messages drop constraint messages_picked_by_fkey;
alter table web.messages drop constraint messages_done_by_fkey;

comment on column web.messages.picked_by is 'The CYBER X Admin account that picked it up (admin_accounts.id).';
comment on column web.messages.done_by is 'The CYBER X Admin account that closed it (admin_accounts.id).';
