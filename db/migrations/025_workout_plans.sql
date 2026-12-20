-- 025: membership plans can unlock workouts.
--
--   sections.requires_plan       a locked section: only clients with a plan that covers it see its workouts and videos
--   plan_sections                which sections a plan unlocks (membership_plans.all_sections = every section)
--   membership_plans.start_mode  the period starts when the owner approves, or at first use (first class or video)
--   several memberships          a client may hold several (one per plan); asking again for a plan still running
--                                is a renewal that starts the day after the current one ends
--   organizations                payment_link / payment_instructions shown to clients, cancel_cutoff_hours
--   late cancellation            a booking the client cancels less than cancel_cutoff_hours before the class
--                                still counts as a class used
--   decide_membership            records how the client paid (cash, payment link, bank transfer, other)

-- ---------------------------------------------------------------------------- columns
alter table public.membership_plans
  add column if not exists start_mode   text not null default 'on_approval'
    check (start_mode in ('on_approval', 'on_first_use')),
  add column if not exists all_sections boolean not null default false;

alter table public.memberships
  add column if not exists start_mode     text not null default 'on_approval'
    check (start_mode in ('on_approval', 'on_first_use')),
  add column if not exists all_sections   boolean not null default false,
  add column if not exists payment_method text
    check (payment_method in ('cash', 'payment_link', 'bank_transfer', 'other')),
  add column if not exists payment_note   text check (payment_note is null or length(payment_note) <= 200);
-- An active membership with starts_on null is a first-use membership that hasn't started yet.

alter table public.sections
  add column if not exists requires_plan boolean not null default false;

alter table public.organizations
  add column if not exists payment_link         text
    check (payment_link is null or (payment_link ~ '^https://' and length(payment_link) <= 500)),
  add column if not exists payment_instructions text
    check (payment_instructions is null or length(payment_instructions) <= 1000),
  add column if not exists cancel_cutoff_hours  int not null default 12
    check (cancel_cutoff_hours between 0 and 168);
grant update (payment_link, payment_instructions, cancel_cutoff_hours) on public.organizations to authenticated;

alter table public.bookings add column if not exists cancelled_at timestamptz;

-- ---------------------------------------------------------------------------- plan_sections
create table public.plan_sections (
  plan_id         uuid not null references public.membership_plans (id) on delete cascade,
  section_id      uuid not null,
  organization_id uuid not null,
  primary key (plan_id, section_id),
  foreign key (section_id, organization_id)
    references public.sections (id, organization_id) on delete cascade
);
create index plan_sections_section_idx on public.plan_sections (section_id);

alter table public.plan_sections enable row level security;
grant select on public.plan_sections to authenticated;
grant all on public.plan_sections to service_role;
create policy plan_sections_read on public.plan_sections for select to authenticated
  using (app.is_member_of(organization_id) or app.can_manage(organization_id));

-- ---------------------------------------------------------------------------- who may open what
-- A section is open to the user when it isn't locked, the user manages the organization,
-- or the user has an active membership covering it that is running today (or hasn't started yet).
create or replace function app.section_unlocked(p_section uuid) returns boolean
language sql stable security definer set search_path = public, app as $$
  select exists (
           select 1 from public.sections s
            where s.id = p_section and (not s.requires_plan or app.can_manage(s.organization_id)))
      or exists (
           select 1 from public.memberships m
             join public.sections s on s.id = p_section and s.organization_id = m.organization_id
             join public.organizations o on o.id = m.organization_id
            where m.client_id = app.uid() and m.status = 'active'
              and (m.starts_on is null
                   or (now() at time zone o.timezone)::date between m.starts_on and m.ends_on)
              and (m.all_sections
                   or exists (select 1 from public.plan_sections ps
                               where ps.plan_id = m.plan_id and ps.section_id = p_section)))
$$;

-- A workout is open when at least one section it appears in is open (or it is in no section).
create or replace function app.workout_unlocked(p_workout uuid) returns boolean
language sql stable security definer set search_path = public, app as $$
  select not exists (select 1 from public.section_workouts sw where sw.workout_id = p_workout)
      or exists (select 1 from public.section_workouts sw
                  where sw.workout_id = p_workout and app.section_unlocked(sw.section_id))
$$;

-- A picture or video is open unless every workout it belongs to is locked
-- (section covers, class pictures and home backgrounds are never locked).
create or replace function app.media_unlocked(p_media uuid) returns boolean
language sql stable security definer set search_path = public, app as $$
  select not exists (select 1 from public.workout_media wm where wm.media_id = p_media)
      or exists (select 1 from public.workout_media wm
                  where wm.media_id = p_media and app.workout_unlocked(wm.workout_id))
$$;

grant execute on function app.section_unlocked(uuid), app.workout_unlocked(uuid), app.media_unlocked(uuid)
  to authenticated, service_role;

drop policy if exists section_workouts_read on public.section_workouts;
create policy section_workouts_read on public.section_workouts for select to authenticated
  using (app.is_member_of(organization_id) and app.section_unlocked(section_id));

drop policy if exists workouts_read on public.workouts;
create policy workouts_read on public.workouts for select to authenticated
  using (app.is_member_of(organization_id) and app.workout_unlocked(id));

drop policy if exists workout_media_read on public.workout_media;
create policy workout_media_read on public.workout_media for select to authenticated
  using (app.is_member_of(organization_id) and app.workout_unlocked(workout_id));

drop policy if exists media_select on public.media;
create policy media_select on public.media for select to authenticated
  using (app.is_super_admin()
         or app.is_owner_of(organization_id)
         or (status = 'published' and app.is_member_of(organization_id) and app.media_unlocked(id)));

-- ---------------------------------------------------------------------------- client: what is locked
-- Sections of my organization that are locked for me, with the plans that would unlock each one.
create or replace function public.locked_sections()
returns table (section_id uuid, plan_id uuid, plan_name text, price_cents int, currency text,
               classes int, valid_days int)
language sql stable security definer set search_path = public, app as $$
  select s.id, p.id, p.name, p.price_cents, p.currency, p.classes, p.valid_days
    from public.sections s
    left join public.membership_plans p
      on p.organization_id = s.organization_id and p.active
     and (p.all_sections or exists (select 1 from public.plan_sections ps
                                     where ps.plan_id = p.id and ps.section_id = s.id))
   where s.requires_plan and s.organization_id = app.my_org() and not app.section_unlocked(s.id)
   order by s.position, p.price_cents
$$;

-- First use: opening a section (or one of its videos) starts the client's first-use memberships that cover it.
create or replace function public.use_section(p_section uuid)
returns int
language plpgsql security definer set search_path = public, app as $$
declare n int;
begin
  update public.memberships m set
    starts_on = (now() at time zone o.timezone)::date,
    ends_on   = (now() at time zone o.timezone)::date + m.valid_days - 1
    from public.organizations o, public.sections s
   where o.id = m.organization_id and s.id = p_section and s.organization_id = m.organization_id
     and m.client_id = app.uid() and m.status = 'active' and m.starts_on is null
     and (m.all_sections or exists (select 1 from public.plan_sections ps
                                     where ps.plan_id = m.plan_id and ps.section_id = p_section));
  get diagnostics n = row_count;
  return n;
end $$;

create or replace function public.use_media(p_media uuid)
returns int
language sql security definer set search_path = public, app as $$
  select coalesce(sum(public.use_section(sw.section_id)), 0)::int
    from public.workout_media wm
    join public.section_workouts sw on sw.workout_id = wm.workout_id
   where wm.media_id = p_media
$$;

-- ---------------------------------------------------------------------------- owner: plans
drop function if exists public.save_membership_plan(uuid, text, text, int, text, int, int, boolean);
create function public.save_membership_plan(
  p_id uuid, p_name text, p_description text, p_price_cents int, p_currency text,
  p_classes int, p_valid_days int, p_active boolean default true,
  p_start_mode text default null, p_all_sections boolean default null)  -- null = keep as it is
returns public.membership_plans
language plpgsql security definer set search_path = public, app as $$
declare
  o uuid := app.require_manager();
  r public.membership_plans;
begin
  if coalesce(length(btrim(p_name)), 0) = 0 then raise exception 'name_missing' using errcode = 'P0001'; end if;
  if p_currency !~ '^[A-Z]{3}$' then raise exception 'invalid_currency' using errcode = 'P0001'; end if;
  if p_start_mode is not null and p_start_mode not in ('on_approval', 'on_first_use') then
    raise exception 'invalid_start_mode' using errcode = 'P0001';
  end if;
  if p_id is null then
    insert into public.membership_plans (organization_id, name, description, price_cents, currency, classes,
                                         valid_days, active, start_mode, all_sections)
    values (o, btrim(p_name), nullif(btrim(p_description), ''), p_price_cents, p_currency, p_classes, p_valid_days,
            coalesce(p_active, true), coalesce(p_start_mode, 'on_approval'), coalesce(p_all_sections, false))
    returning * into r;
  else
    update public.membership_plans set
      name = btrim(p_name), description = nullif(btrim(p_description), ''), price_cents = p_price_cents,
      currency = p_currency, classes = p_classes, valid_days = p_valid_days, active = coalesce(p_active, true),
      start_mode = coalesce(p_start_mode, start_mode), all_sections = coalesce(p_all_sections, all_sections)
    where id = p_id and organization_id = o
    returning * into r;
    if r.id is null then raise exception 'not_found' using errcode = 'P0001'; end if;
  end if;
  return r;
end $$;

-- which sections a plan unlocks (replaces the list); a section it unlocks becomes locked
create or replace function public.set_plan_sections(p_plan uuid, p_sections uuid[])
returns void
language plpgsql security definer set search_path = public, app as $$
declare o uuid := app.require_manager();
begin
  if not exists (select 1 from public.membership_plans where id = p_plan and organization_id = o) then
    raise exception 'not_found' using errcode = 'P0001';
  end if;
  if exists (select 1 from unnest(coalesce(p_sections, '{}')) x(id)
              where not exists (select 1 from public.sections s where s.id = x.id and s.organization_id = o)) then
    raise exception 'not_found' using errcode = 'P0001';
  end if;
  delete from public.plan_sections where plan_id = p_plan;
  insert into public.plan_sections (plan_id, section_id, organization_id)
  select distinct p_plan, x.id, o from unnest(coalesce(p_sections, '{}')) x(id);
  update public.sections set requires_plan = true
   where organization_id = o and id = any(coalesce(p_sections, '{}'));
end $$;

-- ---------------------------------------------------------------------------- client: request
-- Several memberships are allowed. Only one request per plan may wait for the owner.
create or replace function public.request_membership(p_plan uuid)
returns public.memberships
language plpgsql security definer set search_path = public, app as $$
declare
  u  uuid := app.require_login();
  pr public.profiles;
  pl public.membership_plans;
  m  public.memberships;
begin
  select * into pr from public.profiles where id = u;
  select * into pl from public.membership_plans where id = p_plan;
  if pl.id is null or not pl.active or pr.role is distinct from 'client'
     or pr.organization_id is distinct from pl.organization_id then
    raise exception 'not_found' using errcode = 'P0001';
  end if;
  if exists (select 1 from public.memberships where client_id = u and plan_id = p_plan and status = 'pending') then
    raise exception 'membership_already_requested' using errcode = 'P0001';
  end if;
  insert into public.memberships (organization_id, plan_id, client_id, name, classes, valid_days, price_cents,
                                  currency, start_mode, all_sections)
  values (pl.organization_id, pl.id, u, pl.name, pl.classes, pl.valid_days, pl.price_cents, pl.currency,
          pl.start_mode, pl.all_sections)
  returning * into m;
  insert into public.events (type, payload) values ('membership.requested', jsonb_build_object('membership_id', m.id));
  return m;
end $$;

-- ---------------------------------------------------------------------------- owner: approve
-- Approving = payment received. A renewal (same plan still running) starts the day after it ends;
-- a first-use membership waits for its first class or video.
drop function if exists public.decide_membership(uuid, boolean);
create function public.decide_membership(p_id uuid, p_accept boolean,
                                         p_payment_method text default null, p_payment_note text default null)
returns public.memberships
language plpgsql security definer set search_path = public, app as $$
declare
  o      uuid := app.require_manager();
  tz     text;
  today  date;
  m      public.memberships;
  prev   date;
  starts date;
begin
  if p_payment_method is not null
     and p_payment_method not in ('cash', 'payment_link', 'bank_transfer', 'other') then
    raise exception 'invalid_payment_method' using errcode = 'P0001';
  end if;
  select timezone into tz from public.organizations where id = o;
  today := (now() at time zone tz)::date;
  select * into m from public.memberships where id = p_id and organization_id = o and status = 'pending' for update;
  if m.id is null then raise exception 'not_found' using errcode = 'P0001'; end if;

  if p_accept then
    select max(x.ends_on) into prev from public.memberships x
     where x.client_id = m.client_id and x.plan_id = m.plan_id and x.id <> m.id
       and x.status = 'active' and x.ends_on >= today;
    if prev is not null then
      starts := prev + 1;
    elsif m.start_mode = 'on_first_use' then
      starts := null;
    else
      starts := today;
    end if;
  end if;

  update public.memberships set
    status = case when p_accept then 'active' else 'declined' end,
    starts_on = starts,
    ends_on = starts + valid_days - 1,
    payment_method = case when p_accept then p_payment_method end,
    payment_note = case when p_accept then nullif(btrim(p_payment_note), '') end,
    decided_at = now()
  where id = m.id
  returning * into m;
  insert into public.events (type, payload)
  values ('membership.decided', jsonb_build_object('membership_id', m.id, 'accepted', p_accept));
  return m;
end $$;

-- ---------------------------------------------------------------------------- classes used
-- Waiting or confirmed bookings, plus bookings the client cancelled too late.
create or replace function app.membership_used(p_membership uuid) returns int
language sql stable security definer set search_path = public as $$
  select count(*)::int from public.bookings b
    join public.organizations o on o.id = b.organization_id
   where b.membership_id = p_membership
     and (b.status in ('pending', 'accepted')
          or (b.status = 'cancelled' and b.cancelled_by = 'client'
              and b.cancelled_at > b.starts_at - make_interval(hours => o.cancel_cutoff_hours)))
$$;

create or replace function app.booking_cancelled_at() returns trigger
language plpgsql as $$
begin
  if new.status = 'cancelled' and old.status is distinct from 'cancelled' then
    new.cancelled_at := now();
  end if;
  return new;
end $$;
drop trigger if exists bookings_cancelled_at on public.bookings;
create trigger bookings_cancelled_at before update of status on public.bookings
  for each row execute function app.booking_cancelled_at();

-- Booking a class uses a covering membership; a first-use membership starts on that class's day.
create or replace function app.attach_membership() returns trigger
language plpgsql security definer set search_path = public, app as $$
declare
  tz  text;
  day date;
  mid uuid;
begin
  if new.membership_id is not null or new.availability_id is null then return new; end if;
  select timezone into tz from public.organizations where id = new.organization_id;
  day := (new.starts_at at time zone tz)::date;
  select m.id into mid
    from public.memberships m
    join public.plan_classes pc on pc.plan_id = m.plan_id and pc.availability_id = new.availability_id
   where m.client_id = new.client_id and m.status = 'active'
     and (m.starts_on is null or day between m.starts_on and m.ends_on)
     and (m.classes is null or app.membership_used(m.id) < m.classes)
   order by m.starts_on is null, m.ends_on, m.created_at
   limit 1;
  if mid is not null then
    new.membership_id := mid;
    update public.memberships set starts_on = day, ends_on = day + valid_days - 1
     where id = mid and starts_on is null;
  end if;
  return new;
end $$;

-- ---------------------------------------------------------------------------- grants
revoke all on function public.locked_sections(), public.use_section(uuid), public.use_media(uuid),
  public.save_membership_plan(uuid, text, text, int, text, int, int, boolean, text, boolean),
  public.set_plan_sections(uuid, uuid[]), public.decide_membership(uuid, boolean, text, text) from public;
grant execute on function public.locked_sections(), public.use_section(uuid), public.use_media(uuid),
  public.save_membership_plan(uuid, text, text, int, text, int, int, boolean, text, boolean),
  public.set_plan_sections(uuid, uuid[]), public.decide_membership(uuid, boolean, text, text)
  to authenticated, service_role;
