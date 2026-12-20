-- Tests for migration 025 (plans that unlock workouts). Run on a throwaway database after the migrations,
-- on its own or after security_test.sql:
--   psql "$DB_URL" -v ON_ERROR_STOP=1 -f db/tests/workout_plans_test.sql

\set QUIET on
\set owner  '''a0000000-0000-0000-0000-000000000001'''
\set c1     '''a0000000-0000-0000-0000-000000000002'''
\set c2     '''a0000000-0000-0000-0000-000000000003'''
\set other  '''a0000000-0000-0000-0000-000000000004'''

create schema if not exists plans_test;
grant usage on schema plans_test to authenticated, service_role;

create or replace function plans_test.ok(cond boolean, msg text) returns void language plpgsql as $$
begin
  if cond is distinct from true then raise exception 'FAILED: %', msg; end if;
  raise notice 'ok - %', msg;
end $$;

create or replace function plans_test.fails(sql text, expected text, msg text) returns void language plpgsql as $$
begin
  begin
    execute sql;
  exception when others then
    if position(expected in sqlerrm) > 0 then raise notice 'ok - %', msg; return; end if;
    raise exception 'FAILED: % (got "%")', msg, sqlerrm;
  end;
  raise exception 'FAILED: % (no error)', msg;
end $$;

create or replace function plans_test.login(u uuid, email text) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', u, 'email', email)::text, false)
$$;
grant execute on all functions in schema plans_test to authenticated, service_role;

-- ---------------------------------------------------------------- owner sets up the studio
reset role; select plans_test.login(:owner, 'plans.owner@example.com'); set role authenticated;
select public.create_organization('Plans Studio', 'none');
insert into public.sections (organization_id, name, position) select app.my_org(), 'Shoulders', 1;
insert into public.sections (organization_id, name, position) select app.my_org(), 'Legs', 2;
insert into public.workouts (organization_id, name, sets, reps) select app.my_org(), 'Cobra', 3, 10;
insert into public.workouts (organization_id, name, sets, reps) select app.my_org(), 'Squat', 3, 10;
insert into public.section_workouts (section_id, workout_id, organization_id)
  select s.id, w.id, s.organization_id from public.sections s join public.workouts w
      on (s.name, w.name) in (('Shoulders', 'Cobra'), ('Legs', 'Squat'));
-- a class every day, free, 10 places
select count(*) from public.save_availability(null, array[0,1,2,3,4,5,6], 'class', 'Yoga', 'Ana',
  '18:00', '19:00', 60, 10, 0, current_date, null);

reset role;
select set_config('pt.org', (select id::text from public.organizations where name = 'Plans Studio'), false);
select set_config('pt.shoulders', (select id::text from public.sections where name = 'Shoulders'
                                     and organization_id = current_setting('pt.org')::uuid), false);
select set_config('pt.cobra', (select id::text from public.workouts where name = 'Cobra'
                                 and organization_id = current_setting('pt.org')::uuid), false);
-- a published video of Cobra (as the worker would leave it)
insert into public.media (organization_id, kind, status, original_path, file_720)
  values (current_setting('pt.org')::uuid, 'video', 'published', 'uploads/cobra.mp4', 'cobra_720.mp4');
insert into public.workout_media (workout_id, media_id, organization_id)
  select current_setting('pt.cobra')::uuid, id, organization_id from public.media where original_path = 'uploads/cobra.mp4'
     and organization_id = current_setting('pt.org')::uuid;

select plans_test.login(:owner, 'plans.owner@example.com'); set role authenticated;
select set_config('pt.plan', (select id::text from public.save_membership_plan(null, '2 classes + Shoulders', null,
  25000, 'RON', 2, 30, true)), false);
select public.set_plan_sections(current_setting('pt.plan')::uuid, array[current_setting('pt.shoulders')::uuid]);
select count(public.set_class_plans(a.id, array[current_setting('pt.plan')::uuid])) from public.availability a;  -- one row per weekday
select plans_test.ok((select requires_plan from public.sections where name = 'Shoulders'),
                     'a section added to a plan becomes locked');
select plans_test.ok((select count(*) from public.workouts) = 2, 'the owner still sees every workout');
update public.organizations set payment_link = 'https://paypal.me/plansstudio',
                                payment_instructions = 'Pay at the desk or by PayPal';
select plans_test.ok((select payment_link from public.organizations) = 'https://paypal.me/plansstudio',
                     'owner saves a payment link');
select plans_test.fails($$update public.organizations set payment_link = 'http://insecure.example.com'$$,
                        'check constraint', 'payment link must be https');

-- ---------------------------------------------------------------- client without a plan
reset role; select plans_test.login(:c1, 'plans.c1@example.com'); set role authenticated;
select public.join_organization('plansstudio');
select plans_test.ok((select count(*) from public.sections) = 2, 'client sees both sections (one with a lock)');
select plans_test.ok((select array_agg(name) from public.workouts) = array['Squat'],
                     'client sees Squat (free) but not Cobra (locked)');
select plans_test.ok((select count(*) from public.media) = 0, 'client cannot see the locked video');
select plans_test.ok((select count(*) from public.section_workouts) = 1, 'locked section''s list is hidden');
select plans_test.ok((select plan_name from public.locked_sections()) = '2 classes + Shoulders',
                     'locked_sections names the plan that unlocks Shoulders');

-- ---------------------------------------------------------------- request and approval
select set_config('pt.m1', (select id::text from public.request_membership(current_setting('pt.plan')::uuid)), false);
select plans_test.fails($$select public.request_membership(current_setting('pt.plan')::uuid)$$,
                        'membership_already_requested', 'only one waiting request per plan');
select plans_test.fails($$select public.decide_membership(current_setting('pt.m1')::uuid, true)$$,
                        'forbidden', 'client cannot approve their own request');

reset role; select plans_test.login(:owner, 'plans.owner@example.com'); set role authenticated;
select plans_test.fails($$select public.decide_membership(current_setting('pt.m1')::uuid, true, 'crypto')$$,
                        'invalid_payment_method', 'unknown payment method is refused');
select plans_test.ok((select status = 'active' and starts_on = current_date and ends_on = current_date + 29
                             and payment_method = 'cash'
                        from public.decide_membership(current_setting('pt.m1')::uuid, true, 'cash', 'paid at desk')),
                     'owner confirms payment: active for 30 days from today, method recorded');

reset role; select plans_test.login(:c1, 'plans.c1@example.com'); set role authenticated;
select plans_test.ok((select count(*) from public.workouts) = 2, 'with the plan, client sees Cobra too');
select plans_test.ok((select count(*) from public.media) = 1, 'with the plan, client sees the video');
select plans_test.ok(not exists (select 1 from public.locked_sections()), 'nothing is locked any more');

-- ---------------------------------------------------------------- classes and late cancellation
select set_config('pt.slot1', (select starts_at::text from public.available_slots() order by starts_at offset 1 limit 1), false);
select set_config('pt.slot2', (select starts_at::text from public.available_slots() order by starts_at offset 2 limit 1), false);
select set_config('pt.b1', (select id::text from public.request_booking(current_setting('pt.slot1')::timestamptz)), false);
select plans_test.ok((select membership_id from public.bookings where id = current_setting('pt.b1')::uuid)
                       = current_setting('pt.m1')::uuid, 'booking the class uses the membership');
select plans_test.ok(app.membership_used(current_setting('pt.m1')::uuid) = 1, 'one class used');

reset role; update public.organizations set cancel_cutoff_hours = 168 where id = current_setting('pt.org')::uuid;
select plans_test.login(:c1, 'plans.c1@example.com'); set role authenticated;
select public.cancel_booking(current_setting('pt.b1')::uuid);
select plans_test.ok(app.membership_used(current_setting('pt.m1')::uuid) = 1,
                     'cancelled inside the cut-off: the class still counts');

reset role; update public.organizations set cancel_cutoff_hours = 0 where id = current_setting('pt.org')::uuid;
select plans_test.ok(app.membership_used(current_setting('pt.m1')::uuid) = 0,
                     'cancelled before the cut-off: the class comes back');

-- ---------------------------------------------------------------- renewal
select plans_test.login(:c1, 'plans.c1@example.com'); set role authenticated;
select set_config('pt.m2', (select id::text from public.request_membership(current_setting('pt.plan')::uuid)), false);
reset role; select plans_test.login(:owner, 'plans.owner@example.com'); set role authenticated;
select plans_test.ok((select starts_on = current_date + 30
                        from public.decide_membership(current_setting('pt.m2')::uuid, true, 'bank_transfer')),
                     'renewal starts the day after the current one ends');

-- ---------------------------------------------------------------- first use + all sections
select set_config('pt.studio', (select id::text from public.save_membership_plan(null, 'Studio monthly', null,
  60000, 'RON', null, 30, true, 'on_first_use', true)), false);
select plans_test.ok((select start_mode from public.save_membership_plan(current_setting('pt.studio')::uuid,
  'Studio monthly', 'Unlimited', 60000, 'RON', null, 30, true)) = 'on_first_use',
                     'editing without the new fields keeps them (older app versions)');

reset role; select plans_test.login(:c2, 'plans.c2@example.com'); set role authenticated;
select public.join_organization('plansstudio');
select plans_test.ok((select count(distinct plan_name) from public.locked_sections()) = 2,
                     'Shoulders can be unlocked by both plans');
select set_config('pt.m3', (select id::text from public.request_membership(current_setting('pt.studio')::uuid)), false);
reset role; select plans_test.login(:owner, 'plans.owner@example.com'); set role authenticated;
select plans_test.ok((select status = 'active' and starts_on is null
                        from public.decide_membership(current_setting('pt.m3')::uuid, true, 'payment_link')),
                     'first-use plan: active, period not started yet');
reset role; select plans_test.login(:c2, 'plans.c2@example.com'); set role authenticated;
select plans_test.ok((select count(*) from public.workouts) = 2, 'all-sections plan unlocks every workout');
select plans_test.ok(public.use_media((select id from public.media limit 1)) = 1, 'opening the video starts it');
reset role;
select plans_test.ok((select starts_on = current_date and ends_on = current_date + 29
                        from public.memberships where id = current_setting('pt.m3')::uuid),
                     'period runs 30 days from first use');

-- ---------------------------------------------------------------- expiry
update public.memberships set starts_on = current_date - 60, ends_on = current_date - 31
 where id in (current_setting('pt.m1')::uuid, current_setting('pt.m2')::uuid);
select plans_test.login(:c1, 'plans.c1@example.com'); set role authenticated;
select plans_test.ok((select count(*) from public.workouts) = 1, 'after the plan ends Cobra is locked again');

-- ---------------------------------------------------------------- another organization
reset role; select plans_test.login(:other, 'plans.other@example.com'); set role authenticated;
select public.create_organization('Other Studio', 'none');
select set_config('pt.otherplan', (select id::text from public.save_membership_plan(null, 'Other', null,
  100, 'EUR', 1, 30, true)), false);
select plans_test.fails($$select public.set_plan_sections(current_setting('pt.otherplan')::uuid,
                                                         array[current_setting('pt.shoulders')::uuid])$$,
                        'not_found', 'an owner cannot attach another organization''s section');
select plans_test.ok((select count(*) from public.plan_sections) = 0, 'and cannot see its plan sections');

reset role;
drop schema plans_test cascade;
\echo 'Workout plan tests passed.'
