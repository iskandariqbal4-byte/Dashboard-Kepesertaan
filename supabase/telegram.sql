-- Pengingat kontrak lewat Telegram (opsional). Jalankan setelah setup.sql.
-- Aman dijalankan ulang. Token dan chat ID disimpan di Supabase Vault, bukan di file ini:
--   telegram_bot_token, telegram_chat_id  (lihat README.md)
-- Pesan hanya berisi judul, tanggal berakhir, dan PIC; nilai kontrak tidak dikirim.

create extension if not exists pg_net;
create extension if not exists pg_cron;

create table if not exists public.reminder_log (
  contract_id text not null references public.contracts(id) on delete cascade,
  end_date date not null,
  threshold integer not null,
  request_id bigint not null,
  sent_at timestamptz not null default now(),
  ok boolean not null default false,
  primary key (contract_id, end_date, threshold)
);
alter table public.reminder_log enable row level security;
revoke all on public.reminder_log from anon, authenticated;

create or replace function public.send_contract_reminders() returns text
language plpgsql security definer set search_path = ''
as $$
declare
  token text := (select decrypted_secret from vault.decrypted_secrets where name = 'telegram_bot_token');
  chat text := (select decrypted_secret from vault.decrypted_secrets where name = 'telegram_chat_id');
  hari_ini date := (now() at time zone 'Asia/Jakarta')::date;
  ids text[];
  pesan text;
  req bigint;
begin
  if token is null or chat is null then
    return 'Token atau chat ID Telegram belum diisi di Vault';
  end if;

  -- Cocokkan kiriman sebelumnya dengan jawaban Telegram; yang gagal dihapus supaya dicoba lagi.
  update public.reminder_log l set ok = true
    from net._http_response r where r.id = l.request_id and r.status_code = 200 and not l.ok;
  delete from public.reminder_log l where not l.ok and (
    l.sent_at < now() - interval '5 minutes'
    or exists (select 1 from net._http_response r where r.id = l.request_id));

  with perlu as (
    select c.id, c.title, c.pic, c.end_date, c.end_date - hari_ini as sisa,
      case when c.end_date - hari_ini <= 0 then 0 when c.end_date - hari_ini <= 7 then 7
           when c.end_date - hari_ini <= 30 then 30 else 60 end as batas
    from public.contracts c
    where c.deleted_at is null and c.follow_up in ('belum', 'negosiasi')
      and c.end_date between hari_ini and hari_ini + 60
  ), kirim as (
    select p.* from perlu p
    where not exists (select 1 from public.reminder_log l
      where l.contract_id = p.id and l.end_date = p.end_date and l.threshold = p.batas)
    order by p.end_date, p.id limit 15
  )
  select array_agg(id order by end_date, id), string_agg(
    '• ' || left(title, 150) || E'\n  Berakhir ' || to_char(end_date, 'DD-MM-YYYY')
    || case when sisa = 0 then ' (hari ini)' else ' (' || sisa || ' hari lagi)' end
    || case when pic <> '' then E'\n  PIC: ' || left(pic, 60) else '' end, E'\n' order by end_date, id)
  into ids, pesan from kirim;

  if ids is null then return 'Tidak ada pengingat baru'; end if;

  select net.http_post(
    url := 'https://api.telegram.org/bot' || token || '/sendMessage',
    body := jsonb_build_object('chat_id', chat, 'text', E'Kontrak yang segera berakhir:\n\n' || pesan)
  ) into req;

  insert into public.reminder_log (contract_id, end_date, threshold, request_id)
  select c.id, c.end_date,
    case when c.end_date - hari_ini <= 0 then 0 when c.end_date - hari_ini <= 7 then 7
         when c.end_date - hari_ini <= 30 then 30 else 60 end, req
  from public.contracts c where c.id = any(ids);
  return array_length(ids, 1) || ' kontrak dikirim';
end $$;
revoke execute on function public.send_contract_reminders() from public, anon, authenticated;

-- Setiap 10 menit antara 08.00 dan 08.50 WIB (01 UTC). Pengulangan hanya mengirim yang belum terkirim.
select cron.schedule('pengingat-kontrak', '*/10 1 * * *', 'select public.send_contract_reminders()');

-- ---------- Status dan pesan uji untuk halaman Pengaturan (khusus admin) ----------
create or replace function public.reminder_status() returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
begin
  if not public.is_admin() then raise exception 'Khusus admin'; end if;
  return jsonb_build_object(
    'ready', (select count(*) = 2 from vault.decrypted_secrets
              where name in ('telegram_bot_token', 'telegram_chat_id') and decrypted_secret <> ''),
    'last_sent', (select max(sent_at) from public.reminder_log where ok));
end $$;

create or replace function public.send_test_reminder() returns bigint
language plpgsql security definer set search_path = ''
as $$
declare
  token text := (select decrypted_secret from vault.decrypted_secrets where name = 'telegram_bot_token');
  chat text := (select decrypted_secret from vault.decrypted_secrets where name = 'telegram_chat_id');
begin
  if not public.is_admin() then raise exception 'Khusus admin'; end if;
  if token is null or chat is null then raise exception 'Token atau chat ID belum diisi di Vault'; end if;
  return net.http_post(
    url := 'https://api.telegram.org/bot' || token || '/sendMessage',
    body := jsonb_build_object('chat_id', chat, 'text', 'Pesan uji dari Dashboard Kepesertaan. Pengingat kontrak sudah tersambung.'));
end $$;

-- null = belum ada jawaban; 'ok' = terkirim; selain itu = pesan kesalahan.
create or replace function public.reminder_result(req bigint) returns text
language plpgsql stable security definer set search_path = ''
as $$
begin
  if not public.is_admin() then raise exception 'Khusus admin'; end if;
  return (select case when status_code = 200 then 'ok'
      when status_code in (401, 404) then 'Token bot salah'
      when status_code = 400 then 'Chat ID salah atau bot belum dimasukkan ke grup'
      when status_code = 403 then 'Bot dikeluarkan dari grup atau diblokir'
      else 'Telegram tidak menjawab dengan benar (' || coalesce(status_code::text, 'waktu habis') || ')' end
    from net._http_response where id = req);
end $$;

revoke execute on function public.reminder_status(), public.send_test_reminder(), public.reminder_result(bigint) from public, anon;
grant execute on function public.reminder_status(), public.send_test_reminder(), public.reminder_result(bigint) to authenticated;
