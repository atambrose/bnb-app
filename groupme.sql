-- Breakfast 'n Business: GroupMe connection
-- Run this in Supabase > SQL Editor AFTER you have your GroupMe Bot ID.
-- Replace PASTE_YOUR_BOT_ID_HERE below (keep the single quotes), then click Run.

create extension if not exists pg_net;
create extension if not exists pg_cron with schema pg_catalog;

-- Bot ID lives in a private schema the app cannot read.
create schema if not exists private;
create table if not exists private.settings (key text primary key, value text not null);
insert into private.settings (key, value) values ('groupme_bot_id', 'PASTE_YOUR_BOT_ID_HERE')
  on conflict (key) do update set value = excluded.value;

-- Lets the bot recognize members by their GroupMe account.
alter table public.members add column if not exists groupme_user_id text;

-- Messages copied from GroupMe (members only).
create table if not exists public.groupme_messages (
  id text primary key,
  sender_name text,
  sender_type text,
  user_id text,
  avatar_url text,
  text text,
  created_at timestamptz not null default now()
);
alter table public.groupme_messages enable row level security;
create policy "members read group chat" on public.groupme_messages
  for select to authenticated using (public.is_member());
grant select on public.groupme_messages to authenticated;

-- On/off switches for what the app posts to GroupMe (admins change them in the app).
create table if not exists public.groupme_autos (
  key text primary key,
  label text not null,
  detail text,
  enabled boolean not null default true,
  sort int not null default 0
);
insert into public.groupme_autos (key, label, detail, enabled, sort) values
  ('meeting', 'Meeting reminder', 'Day before each meeting, 5:00 PM', true, 1),
  ('speaker', 'Open speaker slots', 'Two weeks out if nobody has signed up', true, 2),
  ('won', 'Closed-won shoutouts', 'When a referral is marked closed won', true, 3),
  ('logged', 'Logging confirmations', 'Replies when someone uses /ref or /121', true, 4),
  ('weekly', 'Weekly scoreboard', 'Monday mornings, top 3 in closed business', false, 5)
on conflict (key) do nothing;
alter table public.groupme_autos enable row level security;
create policy "members see switches" on public.groupme_autos
  for select to authenticated using (public.is_member());
create policy "admins flip switches" on public.groupme_autos
  for update to authenticated using (public.is_admin()) with check (public.is_admin());
grant select, update on public.groupme_autos to authenticated;

create or replace function public.auto_on(k text) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select enabled from public.groupme_autos where key = k), false)
$$;

-- Posts a message to the group as the bot.
create or replace function public.groupme_post(msg text) returns void
language plpgsql security definer set search_path = public, private as $$
declare bid text;
begin
  select value into bid from private.settings where key = 'groupme_bot_id';
  if bid is null or bid like 'PASTE%' or coalesce(msg, '') = '' then return; end if;
  perform net.http_post(
    url := 'https://api.groupme.com/v3/bots/post',
    body := jsonb_build_object('bot_id', bid, 'text', left(msg, 1000)),
    headers := '{"Content-Type": "application/json"}'::jsonb
  );
end $$;

-- Closed-won shoutout. Prospect names stay private; only members and the amount are posted.
create or replace function public.on_referral_won() returns trigger
language plpgsql security definer set search_path = public as $$
declare giver text; getter text;
begin
  if new.status = 'Won' and old.status is distinct from 'Won' and public.auto_on('won') then
    select name into getter from public.members where id = new.to_member;
    select name into giver from public.members where id = new.from_member;
    perform public.groupme_post(
      'Closed won! ' || getter || ' just closed $' || to_char(coalesce(new.amount, 0), 'FM999,999,990') ||
      ' in business from a referral ' || giver || ' passed. Thank you, ' || split_part(giver, ' ', 1) || '!'
    );
  end if;
  return new;
end $$;
drop trigger if exists referrals_won on public.referrals;
create trigger referrals_won after update on public.referrals
  for each row execute function public.on_referral_won();

create or replace function public.is_meeting_day(d date) returns boolean
language sql immutable as $$
  select d >= date '2027-01-01' and extract(dow from d) = 2
    and (extract(day from d) between 1 and 7 or extract(day from d) between 15 and 21)
$$;

-- Runs every evening: meeting reminder and open speaker slot reminder.
create or replace function public.groupme_evening() returns void
language plpgsql security definer set search_path = public as $$
declare
  today date := (now() at time zone 'America/Chicago')::date;
  tmr date := today + 1;
  two date := today + 14;
  sp text;
  ext boolean;
begin
  if public.auto_on('meeting') and public.is_meeting_day(tmr) then
    select m.name into sp from public.speakers s join public.members m on m.id = s.member_id where s.meeting_date = tmr;
    ext := extract(day from tmr) between 15 and 21 and extract(month from tmr) in (3, 6, 9, 12);
    perform public.groupme_post(
      'Reminder: Breakfast ''n Business is tomorrow at 9:00 AM at the Strano office' ||
      case when sp is not null then '. ' || sp || ' is speaking.' else '.' end ||
      case when ext then ' We stay until 10:45 for the member business meeting.' else '' end ||
      ' Can''t make it? RSVP in the app and send a guest in your place.'
    );
  end if;
  if public.auto_on('speaker') and public.is_meeting_day(two)
     and not exists (select 1 from public.speakers where meeting_date = two) then
    perform public.groupme_post(
      'The speaker slot for ' || to_char(two, 'FMDay, Mon FMDD') || ' is still open. Claim it in the app under Calendar.'
    );
  end if;
end $$;

-- Runs Monday mornings: top 3 in closed business generated this year.
create or replace function public.groupme_weekly() returns void
language plpgsql security definer set search_path = public as $$
declare board text;
begin
  if not public.auto_on('weekly') then return; end if;
  select string_agg(rn || '. ' || name || ', $' || to_char(total, 'FM999,999,990'), E'\n' order by rn) into board
  from (
    select m.name, sum(r.amount) as total, row_number() over (order by sum(r.amount) desc) as rn
    from public.referrals r join public.members m on m.id = r.from_member
    where r.status = 'Won' and extract(year from coalesce(r.closed_at, r.created_at)) = extract(year from now())
    group by m.name order by total desc limit 3
  ) t;
  if board is not null then
    perform public.groupme_post('Weekly scoreboard, closed business generated this year:' || E'\n' || board);
  end if;
end $$;

-- Only the server can run these, never the app.
revoke all on function public.groupme_post(text), public.groupme_evening(), public.groupme_weekly() from public, anon, authenticated;
grant execute on function public.groupme_post(text) to service_role;

-- Schedules (times are UTC: 23:00 = 5 PM Central in winter, 6 PM in summer; 14:00 = 8 AM Central in winter).
select cron.schedule('bnb-evening', '0 23 * * *', $$select public.groupme_evening()$$);
select cron.schedule('bnb-weekly', '0 14 * * 1', $$select public.groupme_weekly()$$);
