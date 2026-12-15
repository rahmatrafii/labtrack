-- Jalankan di SQL Editor proyek Supabase LabTrack.
begin;

create table if not exists public.labs (
  id uuid primary key default gen_random_uuid(),
  name text not null unique check (length(name) between 1 and 255)
);

create table if not exists public.devices (
  id uuid primary key default gen_random_uuid(),
  lab_id uuid not null references public.labs(id),
  computer_name text not null check (length(computer_name) between 1 and 255),
  unique (lab_id, computer_name)
);

create table if not exists public.scans (
  id uuid primary key,
  device_id uuid not null references public.devices(id),
  scanned_at timestamptz not null,
  received_at timestamptz not null default now(),
  data jsonb not null check (jsonb_typeof(data) = 'object')
);

create index if not exists scans_device_time_idx on public.scans (device_id, scanned_at desc);
alter table public.labs enable row level security;
alter table public.devices enable row level security;
alter table public.scans enable row level security;
revoke all on public.labs, public.devices, public.scans from public, anon, authenticated, service_role;
grant usage on schema public to service_role;
grant select, insert on public.labs, public.devices to service_role;
grant update (name) on public.labs to service_role;
grant update (computer_name) on public.devices to service_role;
grant insert on public.scans to service_role;

-- Satu transaksi untuk lab, komputer, dan hasil scan.
create or replace function public.record_lab_scan(p_id uuid, p_data jsonb)
returns uuid language plpgsql security invoker set search_path = ''
as $$
declare
  v_lab uuid;
  v_device uuid;
begin
  insert into public.labs (name)
  values (coalesce(nullif(btrim(p_data->>'lab'), ''), 'Lab'))
  on conflict (name) do update set name = excluded.name
  returning id into v_lab;

  insert into public.devices (lab_id, computer_name)
  values (v_lab, upper(btrim(p_data->>'nama_komputer')))
  on conflict (lab_id, computer_name) do update set computer_name = excluded.computer_name
  returning id into v_device;

  insert into public.scans (id, device_id, scanned_at, data)
  values (p_id, v_device, (p_data->>'waktu_scan')::timestamptz, p_data);
  return p_id;
end;
$$;

revoke all on function public.record_lab_scan(uuid, jsonb) from public, anon, authenticated;
grant execute on function public.record_lab_scan(uuid, jsonb) to service_role;
notify pgrst, 'reload schema';
commit;
