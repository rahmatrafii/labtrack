-- Kode aset berlaku di seluruh lab. Tidak mengubah perangkat atau scan lama.
begin;
alter table public.devices add column if not exists receipt_hash text
  check (receipt_hash ~ '^[0-9a-f]{64}$');
create unique index if not exists devices_asset_code_unique
  on public.devices (upper(btrim(kode_aset))) where kode_aset is not null;

-- Jangan biarkan jalur lama menggabungkan dua unit hanya berdasarkan kode.
revoke execute on function public.record_lab_scan(uuid, jsonb) from service_role;
grant update (lab_id) on public.devices to service_role;

create or replace function public.record_inventory_scan(
  p_id uuid, p_data jsonb, p_receipt_hash text
) returns uuid language plpgsql security invoker set search_path = ''
as $$
declare
  v_code text := upper(btrim(p_data->>'kode_aset'));
  v_name text := p_data->>'lab';
  v_lab uuid;
  v_device uuid;
  v_hash text;
begin
  if v_code is null or v_code !~ '^[A-Z0-9_-]{2,32}$'
     or v_name is null or v_name not in ('Lab Network', 'Lab Basis Data', 'Lab Multimedia')
     or p_receipt_hash is null or p_receipt_hash !~ '^[0-9a-f]{64}$'
     or jsonb_typeof(p_data) <> 'object'
     or not (p_data ?& array['kode_aset','lab','jenis_perangkat','waktu_scan','merek','model','cpu','ram_gb','disk','os'])
     or (select count(*) from jsonb_object_keys(p_data)) <> 10 then
    raise exception 'Format inventaris tidak valid';
  end if;

  -- Serialisasi dua pendaftaran serentak, termasuk ketika perangkat belum ada.
  perform pg_advisory_xact_lock(hashtext(v_code));
  select id, receipt_hash into v_device, v_hash from public.devices
    where upper(btrim(kode_aset)) = v_code;
  if v_device is not null and v_hash is distinct from p_receipt_hash then
    raise sqlstate 'PT409' using message = 'asset_conflict';
  end if;

  insert into public.labs (name) values (v_name)
  on conflict (name) do update set name = excluded.name returning id into v_lab;
  if v_device is null then
    insert into public.devices (lab_id, kode_aset, receipt_hash)
    values (v_lab, v_code, p_receipt_hash) returning id into v_device;
  else
    update public.devices set lab_id = v_lab where id = v_device and lab_id <> v_lab;
  end if;

  insert into public.scans (id, device_id, scanned_at, data)
  values (p_id, v_device, (p_data->>'waktu_scan')::timestamptz,
          jsonb_set(p_data, '{kode_aset}', to_jsonb(v_code)));
  return p_id;
end;
$$;
revoke all on function public.record_inventory_scan(uuid, jsonb, text) from public, anon, authenticated;
grant execute on function public.record_inventory_scan(uuid, jsonb, text) to service_role;
notify pgrst, 'reload schema';
commit;
