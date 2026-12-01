-- ============================================================================
-- Driver registration support
--
-- Run AFTER 20261129090000_align_schema_with_app.sql. Safe to run twice.
--
-- 1. Removes the old auto-create-driver trigger (if it exists). The app now
--    creates the `drivers` row itself (AuthApi.signUpDriver). With both, the
--    second insert would fail with a duplicate key.
--    To see which triggers exist on auth.users, run:
--      select tgname from pg_trigger
--       where tgrelid = 'auth.users'::regclass and not tgisinternal;
--    If one other than on_auth_user_created_driver inserts into `drivers`,
--    drop it too:  drop trigger "<name>" on auth.users;
--
-- 2. `vehicles` has row-level security but no policies, so drivers could not
--    add or read their own vehicle. These policies fix that.
-- ============================================================================

drop trigger if exists on_auth_user_created_driver on auth.users;

-- A driver can read the vehicles assigned to them.
drop policy if exists "drivers read own vehicles" on public.vehicles;
create policy "drivers read own vehicles"
  on public.vehicles
  for select
  to authenticated
  using (driver_id = (select auth.uid()));

-- A driver can add a vehicle for themselves: not owned by a fleet, and never
-- premium (premium is granted by an admin).
drop policy if exists "drivers add own vehicle" on public.vehicles;
create policy "drivers add own vehicle"
  on public.vehicles
  for insert
  to authenticated
  with check (
    driver_id = (select auth.uid())
    and fleet_id is null
    and is_premium = false
  );

-- A driver can edit their own non-fleet vehicle, but only these columns.
drop policy if exists "drivers update own vehicle" on public.vehicles;
create policy "drivers update own vehicle"
  on public.vehicles
  for update
  to authenticated
  using (driver_id = (select auth.uid()))
  with check (driver_id = (select auth.uid()) and fleet_id is null);

revoke update on public.vehicles from authenticated;
grant update (vehicle_type_id, plate_number, year, brand, model, image)
  on public.vehicles to authenticated;