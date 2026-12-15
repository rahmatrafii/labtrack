-- Jalankan setelah 001_labtrack.sql. Riwayat scan lama tetap utuh.
begin;

alter table public.devices alter column computer_name drop not null;
alter table public.devices add column if not exists kode_aset text
  check (length(btrim(kode_aset)) between 1 and 255);
create unique index if not exists devices_lab_aset_idx on public.devices (lab_id, kode_aset);

-- Hanya BAT inventaris yang sudah mengirim jenis_perangkat dan kode lewat nama_komputer.
-- Hindari menganggap nama Windows dari versi terdahulu sebagai kode aset.
update public.devices d
set kode_aset = d.computer_name
where d.kode_aset is null and d.computer_name is not null
  and exists (
    select 1 from public.scans s
    where s.device_id = d.id and s.data ? 'jenis_perangkat'
      and upper(btrim(s.data->>'nama_komputer')) = d.computer_name
  );

revoke update (computer_name) on public.devices from service_role;
grant update (kode_aset) on public.devices to service_role;

create or replace function public.record_lab_scan(p_id uuid, p_data jsonb)
returns uuid language plpgsql security invoker set search_path = ''
as $$
declare
  v_lab uuid;
  v_device uuid;
  v_code text := btrim(coalesce(p_data->>'kode_aset', p_data->>'nama_komputer'));
  v_lab_name text := p_data->>'lab';
  v_data jsonb;
begin
  if nullif(v_code, '') is null or v_lab_name is null
     or v_lab_name not in ('Lab Network', 'Lab Basis Data', 'Lab Multimedia')
     or nullif(btrim(p_data->>'jenis_perangkat'), '') is null then
    raise exception 'Identitas inventaris tidak lengkap atau tidak valid';
  end if;

  insert into public.labs (name) values (v_lab_name)
  on conflict (name) do update set name = excluded.name
  returning id into v_lab;

  insert into public.devices (lab_id, kode_aset) values (v_lab, upper(v_code))
  on conflict (lab_id, kode_aset) do update set kode_aset = excluded.kode_aset
  returning id into v_device;

  v_data := jsonb_build_object(
    'kode_aset', v_code, 'lab', v_lab_name, 'jenis_perangkat', p_data->'jenis_perangkat',
    'waktu_scan', p_data->'waktu_scan', 'merek', p_data->'merek', 'model', p_data->'model',
    'cpu', p_data->'cpu', 'ram_gb', p_data->'ram_gb', 'disk', p_data->'disk', 'os', p_data->'os'
  );
  insert into public.scans (id, device_id, scanned_at, data)
  values (p_id, v_device, (p_data->>'waktu_scan')::timestamptz, v_data);
  return p_id;
end;
$$;

revoke all on function public.record_lab_scan(uuid, jsonb) from public, anon, authenticated;
grant execute on function public.record_lab_scan(uuid, jsonb) to service_role;
notify pgrst, 'reload schema';
commit;
