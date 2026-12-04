-- Breakfast 'n Business: database setup
-- Paste this whole file into Supabase > SQL Editor > New query, then click Run. Run it once.

create extension if not exists citext;

-- ============ MEMBERS ============
create table if not exists public.members (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  nick text,
  title text,
  company text,
  email citext not null unique,
  phone text,
  photo_url text,
  role text not null default 'member' check (role in ('member','admin')),
  active boolean not null default true,
  created_at timestamptz not null default now()
);

-- Who is signed in? These look up the signed-in email on the member list.
create or replace function public.my_member_id() returns uuid
language sql stable security definer set search_path = public as $$
  select id from public.members
  where email = (auth.jwt() ->> 'email')::citext and active
  limit 1
$$;

create or replace function public.is_member() returns boolean
language sql stable security definer set search_path = public as $$
  select public.my_member_id() is not null
$$;

create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.members
    where email = (auth.jwt() ->> 'email')::citext and active and role = 'admin'
  )
$$;

-- Members can edit their own profile but cannot make themselves admin.
create or replace function public.protect_member_fields() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then
    new.role := old.role;
    new.active := old.active;
  end if;
  return new;
end $$;

drop trigger if exists members_protect on public.members;
create trigger members_protect before update on public.members
  for each row execute function public.protect_member_fields();

alter table public.members enable row level security;
create policy "members can read members" on public.members
  for select to authenticated using (public.is_member());
create policy "edit own profile or admin" on public.members
  for update to authenticated
  using (id = public.my_member_id() or public.is_admin())
  with check (id = public.my_member_id() or public.is_admin());
create policy "admins add members" on public.members
  for insert to authenticated with check (public.is_admin());
create policy "admins delete members" on public.members
  for delete to authenticated using (public.is_admin());

-- Public directory for visitors: names, titles, companies and photos only. No phone or email.
create or replace view public.member_directory as
  select id, name, nick, title, company, photo_url from public.members where active;

-- ============ REFERRALS ============
create table if not exists public.referrals (
  id bigint generated always as identity primary key,
  from_member uuid not null references public.members(id),
  to_member uuid not null references public.members(id),
  prospect text not null,
  note text,
  status text not null default 'Referred' check (status in ('Referred','Confirmed','Won','Lost')),
  amount numeric(12,2),
  lost_reason text,
  created_at timestamptz not null default now(),
  closed_at timestamptz,
  check (from_member <> to_member)
);
alter table public.referrals enable row level security;
create policy "members read referrals" on public.referrals
  for select to authenticated using (public.is_member());
create policy "members pass referrals as themselves" on public.referrals
  for insert to authenticated with check (from_member = public.my_member_id());
create policy "receiver or admin updates referral" on public.referrals
  for update to authenticated
  using (to_member = public.my_member_id() or public.is_admin())
  with check (to_member = public.my_member_id() or public.is_admin());
create policy "admin or giver deletes unworked referral" on public.referrals
  for delete to authenticated
  using (public.is_admin() or (from_member = public.my_member_id() and status = 'Referred'));

-- ============ ONE-TO-ONES ============
create table if not exists public.one_to_ones (
  id bigint generated always as identity primary key,
  member_a uuid not null references public.members(id),
  member_b uuid not null references public.members(id),
  met_on date not null default current_date,
  created_by uuid references public.members(id) default public.my_member_id(),
  created_at timestamptz not null default now(),
  check (member_a <> member_b)
);
alter table public.one_to_ones enable row level security;
create policy "members read one-to-ones" on public.one_to_ones
  for select to authenticated using (public.is_member());
create policy "members log their own one-to-ones" on public.one_to_ones
  for insert to authenticated
  with check (public.my_member_id() in (member_a, member_b));
create policy "logger or admin deletes one-to-one" on public.one_to_ones
  for delete to authenticated
  using (created_by = public.my_member_id() or public.is_admin());

-- ============ SPEAKERS (anyone can see who is speaking) ============
create table if not exists public.speakers (
  meeting_date date primary key,
  member_id uuid not null references public.members(id),
  created_at timestamptz not null default now()
);
alter table public.speakers enable row level security;
create policy "anyone sees speakers" on public.speakers
  for select to anon, authenticated using (true);
create policy "members claim a slot for themselves" on public.speakers
  for insert to authenticated with check (member_id = public.my_member_id());
create policy "speaker or admin frees a slot" on public.speakers
  for delete to authenticated
  using (member_id = public.my_member_id() or public.is_admin());

-- ============ RSVPS (a guest is required when you can't make it) ============
create table if not exists public.rsvps (
  meeting_date date not null,
  member_id uuid not null references public.members(id),
  status text not null check (status in ('yes','no')),
  guest_name text,
  guest_company text,
  guest_email text,
  updated_at timestamptz not null default now(),
  primary key (meeting_date, member_id),
  check (status = 'yes' or (coalesce(guest_name,'') <> '' and coalesce(guest_company,'') <> '' and coalesce(guest_email,'') <> ''))
);
alter table public.rsvps enable row level security;
create policy "members read rsvps" on public.rsvps
  for select to authenticated using (public.is_member());
create policy "members rsvp for themselves" on public.rsvps
  for insert to authenticated with check (member_id = public.my_member_id());
create policy "members change their rsvp" on public.rsvps
  for update to authenticated
  using (member_id = public.my_member_id()) with check (member_id = public.my_member_id());
create policy "member or admin removes rsvp" on public.rsvps
  for delete to authenticated
  using (member_id = public.my_member_id() or public.is_admin());

-- ============ VISITORS MEMBERS ARE BRINGING ============
create table if not exists public.visitors (
  id bigint generated always as identity primary key,
  meeting_date date not null,
  name text not null,
  company text,
  email text,
  invited_by uuid not null references public.members(id) default public.my_member_id(),
  created_at timestamptz not null default now()
);
alter table public.visitors enable row level security;
create policy "members read visitors" on public.visitors
  for select to authenticated using (public.is_member());
create policy "members add their own visitors" on public.visitors
  for insert to authenticated with check (invited_by = public.my_member_id());
create policy "inviter or admin removes visitor" on public.visitors
  for delete to authenticated
  using (invited_by = public.my_member_id() or public.is_admin());

-- ============ FORMS AND DOCUMENTS ============
create table if not exists public.documents (
  id bigint generated always as identity primary key,
  title text not null,
  category text not null default 'Other',
  visibility text not null default 'Members' check (visibility in ('Members','Everyone')),
  bucket text not null,
  path text not null,
  file_name text,
  created_at timestamptz not null default now()
);
alter table public.documents enable row level security;
create policy "public docs for all, member docs for members" on public.documents
  for select to anon, authenticated using (visibility = 'Everyone' or public.is_member());
create policy "admins add documents" on public.documents
  for insert to authenticated with check (public.is_admin());
create policy "admins delete documents" on public.documents
  for delete to authenticated using (public.is_admin());

-- ============ ALERT PREFERENCES (sending starts in phase 2) ============
create table if not exists public.alert_prefs (
  member_id uuid primary key references public.members(id),
  push boolean not null default true,
  prefs jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);
alter table public.alert_prefs enable row level security;
create policy "members manage their own alerts" on public.alert_prefs
  for all to authenticated
  using (member_id = public.my_member_id()) with check (member_id = public.my_member_id());

-- ============ DASHBOARD NUMBERS (visitors see totals, never referral details) ============
create or replace function public.group_stats(yr int default extract(year from now())::int)
returns json language sql stable security definer set search_path = public as $$
  with m as (select id from public.members where active),
  won as (select * from public.referrals where status = 'Won' and extract(year from coalesce(closed_at, created_at)) = yr),
  closed as (select * from public.referrals where status in ('Won','Lost') and extract(year from coalesce(closed_at, created_at)) = yr),
  given as (select * from public.referrals where extract(year from created_at) = yr),
  o as (select * from public.one_to_ones where extract(year from met_on) = yr)
  select json_build_object(
    'year', yr,
    'closed_amount', coalesce((select sum(amount) from won), 0),
    'won', (select count(*) from won),
    'closed', (select count(*) from closed),
    'referrals', (select count(*) from given),
    'one_to_ones', (select count(*) from o),
    'board', coalesce((select json_agg(json_build_object(
      'id', m.id,
      'generated', coalesce((select sum(amount) from won w where w.from_member = m.id), 0),
      'received', coalesce((select sum(amount) from won w where w.to_member = m.id), 0),
      'given', (select count(*) from given g where g.from_member = m.id),
      'o2o', (select count(*) from o where o.member_a = m.id or o.member_b = m.id)
    )) from m), '[]'::json)
  )
$$;

-- ============ ACCESS ============
grant usage on schema public to anon, authenticated;
grant select, insert, update, delete on public.members, public.referrals, public.one_to_ones,
  public.speakers, public.rsvps, public.visitors, public.documents, public.alert_prefs to authenticated;
grant select on public.speakers, public.documents to anon;
grant select on public.member_directory to anon, authenticated;
grant usage, select on all sequences in schema public to authenticated;
grant execute on function public.group_stats(int), public.my_member_id(), public.is_member(), public.is_admin() to anon, authenticated;

-- ============ FILE STORAGE ============
insert into storage.buckets (id, name, public) values
  ('headshots', 'headshots', true),
  ('docs-public', 'docs-public', true),
  ('docs-members', 'docs-members', false)
on conflict (id) do nothing;

create policy "members upload their own headshot" on storage.objects
  for insert to authenticated
  with check (bucket_id = 'headshots' and ((storage.foldername(name))[1] = public.my_member_id()::text or public.is_admin()));
create policy "members delete their own headshot" on storage.objects
  for delete to authenticated
  using (bucket_id = 'headshots' and ((storage.foldername(name))[1] = public.my_member_id()::text or public.is_admin()));
create policy "admins upload documents" on storage.objects
  for insert to authenticated
  with check (bucket_id in ('docs-public','docs-members') and public.is_admin());
create policy "admins delete documents" on storage.objects
  for delete to authenticated
  using (bucket_id in ('docs-public','docs-members') and public.is_admin());
create policy "members open member documents" on storage.objects
  for select to authenticated
  using (bucket_id = 'docs-members' and public.is_member());

-- ============ STARTING MEMBER LIST ============
insert into public.members (name, nick, title, company, phone, email, role) values
  ('Drew Acther', null, 'Financial Planner', 'Scheffel Financial Services', '314-223-1202', 'achterdrew@yahoo.com', 'member'),
  ('Andrew Ambrose', 'Andy', 'Commercial Banker', 'First National Bank of Waterloo', '618-206-6302', 'aambrose@fnbwaterloo.bank', 'admin'),
  ('LeAnn Henry', null, 'Accountant', 'Ultimate Tax Service', '618-332-0398', 'ultimatetax0398@att.net', 'member'),
  ('Jake Kline', null, 'Travel Agent', 'All Things Disney', '618-960-3442', 'j.kline@dreamvacations.com', 'member'),
  ('Ke''ira Lewis', null, 'Event Venue', 'Events with etc.', '530-870-7894', 'eventswithetc@gmail.com', 'member'),
  ('Dal Mantz', null, 'Auto Glass Repair', 'Auto Glass Repair of STL', '314-626-8941', 'dalmantz@autoglassrepairofstl.com', 'member'),
  ('Michaela Mendez', null, 'Realtor', 'Strano & Associates', '618-795-4701', 'michaela.mendez@strano.com', 'member'),
  ('Katie Russel', null, 'Chiropractor', 'Advantage Family Chiropractic', '618-234-6000', 'info@AFChiro.com', 'member'),
  ('Ciara Wheeler', null, 'HR & Compliance Consultant', 'C.W. Business Advisory Group', '314-803-6161', 'cwheeler@cwbusinessadvisorygroup.com', 'member'),
  ('Mike Williams', null, 'Personal Lines Insurance', 'Park Lane', '314-724-3348', 'info@parklaneinsuranceadvisors.com', 'member')
on conflict (email) do nothing;
