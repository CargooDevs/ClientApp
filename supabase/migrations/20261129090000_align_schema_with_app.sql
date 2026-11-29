-- ============================================================================
-- Align the database with the Flutter app
--
-- Run this AFTER 20261014090000_accept_cargo_candidate.sql and
-- 20261020090000_normalize_ride_lifecycle.sql. It is safe to run twice.
--
-- What it fixes:
--   1. rides.status only allowed the OLD statuses ('requested', 'accepted',
--      ...), but the app and the 20261020 migration use the NEW lifecycle
--      (searching -> driver_assigned -> picking_up -> in_transit -> delivered).
--   2. Customers could insert a ride that was already assigned/finished.
--   3. users / drivers / conversations / messages had no INSERT policies, so
--      sign-up and chat could not write.
--   4. Drivers could edit their own status, rating and cash balance.
--   5. "Registered driver" checks now require status = 'active', so a driver
--      who just signed up ('pending') cannot see jobs or send offers until an
--      admin approves them (set drivers.status = 'active' in the dashboard).
-- ============================================================================


-- ----------------------------------------------------------------------------
-- 1. Ride lifecycle: constraints and existing data
-- ----------------------------------------------------------------------------

-- Drop the old status-related check constraints (the old status list and the
-- old "completed needs a payment" rule). Looked up by definition so it works
-- whatever they were named.
do $$
declare
  c record;
begin
  for c in
    select conname
      from pg_constraint
     where conrelid = 'public.rides'::regclass
       and contype = 'c'
       and pg_get_constraintdef(oid) ilike '%status%'
  loop
    execute format('alter table public.rides drop constraint %I', c.conname);
  end loop;
end;
$$;

-- Convert existing rows to the new names.
update public.rides set status = 'searching'       where status = 'requested';
update public.rides set status = 'driver_assigned' where status = 'accepted';
update public.rides set status = 'in_transit'      where status = 'in_progress';
update public.rides set status = 'delivered'       where status = 'completed';

alter table public.rides
  add constraint rides_status_check
  check (status in (
    'searching', 'driver_assigned', 'picking_up',
    'in_transit', 'delivered', 'cancelled'
  ));

-- A ride that was handed to a driver must have a driver.
alter table public.rides
  add constraint ride_assigned_has_driver
  check (driver_id is not null or status in ('searching', 'cancelled'));

-- Replaces "completed requires payment": a delivered ride must have a payment.
alter table public.rides
  add constraint ride_delivered_requires_payment
  check (status <> 'delivered' or payment_id is not null);


-- ----------------------------------------------------------------------------
-- 2. Customers may only create a fresh, unassigned passenger ride
-- ----------------------------------------------------------------------------
drop policy if exists "users create rides" on public.rides;
create policy "users create rides"
  on public.rides
  for insert
  to authenticated
  with check (
    user_id = (select auth.uid())
    and driver_id is null
    and payment_id is null
    and status = 'searching'
    and ride_type = 'passenger'
  );

-- Drivers see waiting passenger rides only when ACTIVE.
drop policy if exists "registered drivers read searching passenger rides"
  on public.rides;
create policy "registered drivers read searching passenger rides"
  on public.rides
  for select
  to authenticated
  using (
    status = 'searching'
    and ride_type = 'passenger'
    and exists (
      select 1
        from public.drivers d
       where d.driver_id = (select auth.uid())
         and d.status = 'active'
    )
  );


-- ----------------------------------------------------------------------------
-- 3. Profiles: sign-up inserts, and protect sensitive driver columns
-- ----------------------------------------------------------------------------

-- A customer can create only their own profile row.
drop policy if exists "users insert own row" on public.users;
create policy "users insert own row"
  on public.users
  for insert
  to authenticated
  with check (user_id = (select auth.uid()));

-- New drivers start as 'pending' until an admin approves them.
alter table public.drivers alter column status set default 'pending';

-- A driver can create only their own row, and only in the harmless starting
-- state: pending, no fleet, rating 5, no cash balance.
drop policy if exists "drivers insert own pending row" on public.drivers;
create policy "drivers insert own pending row"
  on public.drivers
  for insert
  to authenticated
  with check (
    driver_id = (select auth.uid())
    and status = 'pending'
    and fleet_id is null
    and rating = 5
    and driver_cash_bal = 0
  );

-- Drivers may edit only their name and phone. status, rating and
-- driver_cash_bal can then only be changed from the dashboard / server side.
revoke update on public.drivers from authenticated;
grant update (full_name, phone) on public.drivers to authenticated;


-- ----------------------------------------------------------------------------
-- 4. Cargo marketplace: only ACTIVE drivers see posts and send offers
-- ----------------------------------------------------------------------------
drop policy if exists "cargo drivers read open posts" on public.posts;
create policy "cargo drivers read open posts"
  on public.posts
  for select
  to authenticated
  using (
    status = 'open'
    and category = 'cargo'
    and exists (
      select 1
        from public.drivers d
       where d.driver_id = (select auth.uid())
         and d.status = 'active'
    )
  );

-- Offers must be one of the three known states.
alter table public.post_candidates
  drop constraint if exists post_candidates_status_check;
alter table public.post_candidates
  add constraint post_candidates_status_check
  check (status in ('pending', 'accepted', 'rejected'));

drop policy if exists "registered drivers can propose cargo offers"
  on public.post_candidates;
create policy "registered drivers can propose cargo offers"
  on public.post_candidates
  for insert
  to authenticated
  with check (
    driver_id = (select auth.uid())
    and status = 'pending'
    and proposed_price > 0
    and exists (
      select 1
        from public.drivers d
       where d.driver_id = (select auth.uid())
         and d.status = 'active'
    )
    and exists (
      select 1
        from public.posts p
       where p.post_id = post_candidates.post_id
         and p.status = 'open'
         and p.category = 'cargo'
    )
  );

-- A driver can change the price of their own offer while it is still pending.
drop policy if exists "drivers update own pending offer"
  on public.post_candidates;
create policy "drivers update own pending offer"
  on public.post_candidates
  for update
  to authenticated
  using (
    driver_id = (select auth.uid())
    and status = 'pending'
  )
  with check (
    driver_id = (select auth.uid())
    and status = 'pending'
    and proposed_price > 0
  );


-- ----------------------------------------------------------------------------
-- 5. Chat: create conversations and send messages
-- ----------------------------------------------------------------------------
drop policy if exists "participants create conversations"
  on public.conversations;
create policy "participants create conversations"
  on public.conversations
  for insert
  to authenticated
  with check (
    user_id = (select auth.uid())
    or driver_id = (select auth.uid())
  );

-- The sender must be the signed-in person, and sender/receiver must be the
-- two participants of the conversation (one as user, the other as driver).
drop policy if exists "participants send messages" on public.messages;
create policy "participants send messages"
  on public.messages
  for insert
  to authenticated
  with check (
    sender_id = (select auth.uid())
    and exists (
      select 1
        from public.conversations c
       where c.conv_id = messages.conv_id
         and (
           (messages.sender_type = 'user'
              and messages.receiver_type = 'driver'
              and c.user_id = messages.sender_id
              and c.driver_id = messages.receiver_id)
           or
           (messages.sender_type = 'driver'
              and messages.receiver_type = 'user'
              and c.driver_id = messages.sender_id
              and c.user_id = messages.receiver_id)
         )
    )
  );


-- ----------------------------------------------------------------------------
-- 6. Database functions
-- ----------------------------------------------------------------------------

-- Customer accepts a driver's offer on a cargo post. Creates the ride with the
-- NEW status 'driver_assigned' (the old file wrote 'driver_assigned' and was
-- later edited to 'accepted'; this version is the one to keep).
create or replace function public.accept_cargo_candidate(p_candidate_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_user_id uuid := auth.uid();
  v_candidate public.post_candidates%rowtype;
  v_post public.posts%rowtype;
  v_ride public.rides%rowtype;
begin
  if v_user_id is null then
    raise exception 'Authentication is required to accept a cargo offer.'
      using errcode = '42501';
  end if;

  select *
    into v_candidate
    from public.post_candidates
   where candidate_id = p_candidate_id;

  if not found then
    raise exception 'Cargo offer was not found.' using errcode = 'P0002';
  end if;

  select *
    into v_post
    from public.posts
   where post_id = v_candidate.post_id
   for update;

  if not found then
    raise exception 'Cargo post was not found.' using errcode = 'P0002';
  end if;

  if v_post.user_id is distinct from v_user_id then
    raise exception 'Only the owner can accept an offer.' using errcode = '42501';
  end if;

  select *
    into v_candidate
    from public.post_candidates
   where candidate_id = p_candidate_id
   for update;

  if not found or v_candidate.post_id <> v_post.post_id then
    raise exception 'Cargo offer was not found.' using errcode = 'P0002';
  end if;

  if v_candidate.status <> 'pending' then
    raise exception 'Cargo offer is no longer pending.' using errcode = 'P0001';
  end if;

  if v_post.status <> 'open' then
    raise exception 'Cargo post is no longer open.' using errcode = 'P0001';
  end if;

  if v_candidate.proposed_price is null or v_candidate.proposed_price < 0 then
    raise exception 'Cargo offer has no valid price.' using errcode = '22023';
  end if;

  if nullif(btrim(v_post.pickup_address), '') is null
     or nullif(btrim(v_post.dropoff_address), '') is null then
    raise exception 'Cargo post must have pickup and drop-off addresses.'
      using errcode = '22023';
  end if;

  insert into public.rides (
    user_id,
    driver_id,
    pick_up,
    drop_off,
    total_fare,
    status,
    ride_type
  )
  values (
    v_post.user_id,
    v_candidate.driver_id,
    v_post.pickup_address,
    v_post.dropoff_address,
    v_candidate.proposed_price,
    'driver_assigned',
    'cargo'
  )
  returning * into v_ride;

  update public.posts
     set status = 'matched',
         ride_id = v_ride.ride_id
   where post_id = v_post.post_id;

  update public.post_candidates
     set status = case
       when candidate_id = v_candidate.candidate_id then 'accepted'
       else 'rejected'
     end
   where post_id = v_post.post_id
     and status = 'pending';

  return to_jsonb(v_ride);
end;
$$;

revoke all on function public.accept_cargo_candidate(uuid) from public, anon;
grant execute on function public.accept_cargo_candidate(uuid) to authenticated;

-- Driver takes a waiting passenger ride. Same as before, but the driver must
-- now be ACTIVE (not just registered).
create or replace function public.accept_passenger_ride(p_ride_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_driver_id uuid := auth.uid();
  v_ride public.rides%rowtype;
begin
  if v_driver_id is null then
    raise exception 'Authentication is required to accept a ride.'
      using errcode = '42501';
  end if;

  if not exists (
    select 1
      from public.drivers d
     where d.driver_id = v_driver_id
       and d.status = 'active'
  ) then
    raise exception 'Only active drivers can accept rides.'
      using errcode = '42501';
  end if;

  select *
    into v_ride
    from public.rides
   where ride_id = p_ride_id
   for update;

  if not found then
    raise exception 'Ride was not found.' using errcode = 'P0002';
  end if;

  if v_ride.status <> 'searching'
     or v_ride.driver_id is not null
     or v_ride.ride_type <> 'passenger' then
    raise exception 'Ride is no longer available.' using errcode = 'P0001';
  end if;

  update public.rides
     set driver_id = v_driver_id,
         status = 'driver_assigned'
   where ride_id = v_ride.ride_id
  returning * into v_ride;

  return to_jsonb(v_ride);
end;
$$;

revoke all on function public.accept_passenger_ride(uuid) from public, anon;
grant execute on function public.accept_passenger_ride(uuid) to authenticated;


-- ----------------------------------------------------------------------------
-- 7. Realtime: let the app subscribe to messages and posts
--    (post_candidates and rides were added by the earlier migrations)
-- ----------------------------------------------------------------------------
do $$
declare
  t text;
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    foreach t in array array['messages', 'posts'] loop
      if not exists (
        select 1
          from pg_publication_tables
         where pubname = 'supabase_realtime'
           and schemaname = 'public'
           and tablename = t
      ) then
        execute format('alter publication supabase_realtime add table public.%I', t);
      end if;
    end loop;
  end if;
end;
$$;