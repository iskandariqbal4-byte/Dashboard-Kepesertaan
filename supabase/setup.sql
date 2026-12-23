-- Dashboard Rekapan Bagian Kepesertaan: tabel, aturan akses (RLS), dan penyimpanan PDF.
-- Jalankan seluruh isi file ini di Supabase: SQL Editor > New query > Run.
-- Aman dijalankan ulang; data yang sudah ada tidak dihapus.

-- ---------- Daftar anggota ----------
-- Hanya akun yang ada di tabel ini yang bisa membaca atau mengubah data.
-- Tabel ini hanya bisa diisi dari dashboard Supabase, bukan dari aplikasi.
create table if not exists public.members (
  user_id uuid primary key references auth.users(id) on delete cascade,
  name text not null default '',
  created_at timestamptz not null default now()
);

create or replace function public.is_member() returns boolean
language sql stable security definer set search_path = ''
as $$ select exists (select 1 from public.members where user_id = (select auth.uid())) $$;

-- Peran: 'admin' boleh menghapus permanen dan memulihkan cadangan; 'anggota' tidak.
alter table public.members add column if not exists role text not null default 'anggota';
alter table public.members drop constraint if exists members_role_check;
alter table public.members add constraint members_role_check check (role in ('admin', 'anggota'));

create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = ''
as $$ select exists (select 1 from public.members where user_id = (select auth.uid()) and role = 'admin') $$;

-- ---------- Tabel data ----------
create table if not exists public.links (
  id text primary key check (id ~ '^[A-Za-z0-9_-]{1,64}$'),
  title text not null check (title <> ''),
  url text not null check (url ~* '^https?://'),
  cat text not null default 'Lainnya',
  note text not null default '',
  rev integer not null default 1,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  updated_by uuid default auth.uid()
);

create table if not exists public.contracts (
  id text primary key check (id ~ '^[A-Za-z0-9_-]{1,64}$'),
  title text not null check (title <> ''),
  partner text not null default '',
  type text not null default '',
  start_date date,
  end_date date not null,
  value numeric not null default 0 check (value >= 0),
  note text not null default '',
  files jsonb not null default '[]' check (jsonb_typeof(files) = 'array'),
  rev integer not null default 1,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  updated_by uuid default auth.uid(),
  check (start_date is null or start_date <= end_date)
);

-- Tempat sampah: deleted_at terisi = data ada di sampah.
alter table public.links add column if not exists deleted_at timestamptz;
alter table public.links add column if not exists deleted_by uuid;
alter table public.contracts add column if not exists deleted_at timestamptz;
alter table public.contracts add column if not exists deleted_by uuid;

-- Penanggung jawab, tindak lanjut, dan kontrak asal (untuk perpanjangan / addendum).
alter table public.contracts add column if not exists pic text not null default '';
alter table public.contracts add column if not exists follow_up text not null default 'belum';
alter table public.contracts add column if not exists parent_id text;
alter table public.contracts drop constraint if exists contracts_follow_up_check;
alter table public.contracts add constraint contracts_follow_up_check
  check (follow_up in ('belum', 'negosiasi', 'diperpanjang', 'tidak'));
alter table public.contracts drop constraint if exists contracts_parent_check;
alter table public.contracts add constraint contracts_parent_check check (parent_id <> id);
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'contracts_parent_fkey') then
    alter table public.contracts add constraint contracts_parent_fkey
      foreign key (parent_id) references public.contracts(id) on delete set null;
  end if;
end $$;
create index if not exists contracts_parent_idx on public.contracts (parent_id);

-- Kolom pencatat diisi server, bukan aplikasi. rev naik setiap perubahan dan dipakai
-- aplikasi untuk mendeteksi dua orang mengubah data yang sama.
create or replace function public.touch_row() returns trigger
language plpgsql set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    new.rev := 1;
    new.created_at := now();
  else
    new.rev := old.rev + 1;
    new.created_at := old.created_at;
  end if;
  new.updated_at := now();
  new.updated_by := auth.uid();
  if new.deleted_at is null then
    new.deleted_by := null;
  elsif tg_op = 'UPDATE' and old.deleted_at is not null then
    new.deleted_at := old.deleted_at;
    new.deleted_by := old.deleted_by;
  else
    new.deleted_at := now();
    new.deleted_by := auth.uid();
  end if;
  return new;
end $$;

drop trigger if exists links_touch on public.links;
create trigger links_touch before insert or update on public.links
  for each row execute function public.touch_row();
drop trigger if exists contracts_touch on public.contracts;
create trigger contracts_touch before insert or update on public.contracts
  for each row execute function public.touch_row();

-- Lampiran yang dihapus anggota hanya ditandai "removed"; catatannya tidak boleh hilang.
create or replace function public.keep_files() returns trigger
language plpgsql set search_path = ''
as $$
begin
  if auth.uid() is not null and not public.is_admin() and exists (
    select 1 from jsonb_array_elements(old.files) o
    where not new.files @> jsonb_build_array(jsonb_build_object('id', o->'id'))
  ) then
    raise exception 'Hanya admin yang bisa menghapus lampiran secara permanen';
  end if;
  return new;
end $$;
drop trigger if exists contracts_keep_files on public.contracts;
create trigger contracts_keep_files before update on public.contracts
  for each row execute function public.keep_files();

-- ---------- Riwayat perubahan ----------
-- Diisi otomatis oleh database; tidak ada yang bisa mengubahnya dari aplikasi.
create table if not exists public.history (
  id bigint generated always as identity primary key,
  at timestamptz not null default now(),
  user_id uuid,
  user_name text not null,
  tbl text not null,
  row_id text not null,
  title text not null,
  action text not null,
  changes jsonb not null default '{}'
);
create index if not exists history_row_idx on public.history (row_id, id desc);

create or replace function public.log_change() returns trigger
language plpgsql security definer set search_path = ''
as $$
declare
  o jsonb := case when tg_op = 'INSERT' then '{}'::jsonb else to_jsonb(old) end;
  n jsonb := case when tg_op = 'DELETE' then '{}'::jsonb else to_jsonb(new) end;
  r jsonb := case when tg_op = 'DELETE' then to_jsonb(old) else to_jsonb(new) end;
  act text;
  diff jsonb := '{}';
  uid uuid := auth.uid();
begin
  if tg_op = 'INSERT' then act := 'tambah';
  elsif tg_op = 'DELETE' then act := 'hapus permanen';
  else
    select coalesce(jsonb_object_agg(key, jsonb_build_array(o->key, value)), '{}') into diff
    from jsonb_each(n)
    where o->key is distinct from value
      and key not in ('rev', 'created_at', 'updated_at', 'updated_by', 'deleted_at', 'deleted_by');
    if old.deleted_at is null and new.deleted_at is not null then act := 'hapus';
    elsif old.deleted_at is not null and new.deleted_at is null then act := 'pulihkan';
    elsif diff = '{}' then return null;
    else act := 'ubah';
    end if;
  end if;
  insert into public.history (user_id, user_name, tbl, row_id, title, action, changes)
  values (uid,
    coalesce((select nullif(name, '') from public.members where user_id = uid),
             (select email from auth.users where id = uid), 'Sistem'),
    tg_table_name, r->>'id', r->>'title', act, diff);
  return null;
end $$;

drop trigger if exists links_log on public.links;
create trigger links_log after insert or update or delete on public.links
  for each row execute function public.log_change();
drop trigger if exists contracts_log on public.contracts;
create trigger contracts_log after insert or update or delete on public.contracts
  for each row execute function public.log_change();

-- ---------- Aturan akses ----------
alter table public.members enable row level security;
alter table public.links enable row level security;
alter table public.contracts enable row level security;
alter table public.history enable row level security;

revoke all on public.members, public.links, public.contracts, public.history from anon, authenticated;
grant select on public.members, public.history to authenticated;
grant select, insert, update, delete on public.links, public.contracts to authenticated;
revoke execute on function public.is_member(), public.is_admin() from public, anon;
grant execute on function public.is_member(), public.is_admin() to authenticated;
revoke execute on function public.log_change(), public.touch_row(), public.keep_files() from public, anon, authenticated;

drop policy if exists "lihat keanggotaan sendiri" on public.members;
drop policy if exists "anggota lihat daftar anggota" on public.members;
create policy "anggota lihat daftar anggota" on public.members
  for select to authenticated using ((select public.is_member()));

drop policy if exists "anggota lihat riwayat" on public.history;
create policy "anggota lihat riwayat" on public.history
  for select to authenticated using ((select public.is_member()));

-- Anggota menghapus = memindahkan ke sampah (update). Hapus permanen hanya admin, dan hanya dari sampah.
drop policy if exists "anggota kelola link" on public.links;
drop policy if exists "anggota lihat link" on public.links;
create policy "anggota lihat link" on public.links
  for select to authenticated using ((select public.is_member()));
drop policy if exists "anggota tambah link" on public.links;
create policy "anggota tambah link" on public.links
  for insert to authenticated with check ((select public.is_member()));
drop policy if exists "anggota ubah link" on public.links;
create policy "anggota ubah link" on public.links
  for update to authenticated
  using ((select public.is_member())) with check ((select public.is_member()));
drop policy if exists "admin hapus permanen link" on public.links;
create policy "admin hapus permanen link" on public.links
  for delete to authenticated using (deleted_at is not null and (select public.is_admin()));

drop policy if exists "anggota kelola kontrak" on public.contracts;
drop policy if exists "anggota lihat kontrak" on public.contracts;
create policy "anggota lihat kontrak" on public.contracts
  for select to authenticated using ((select public.is_member()));
drop policy if exists "anggota tambah kontrak" on public.contracts;
create policy "anggota tambah kontrak" on public.contracts
  for insert to authenticated with check ((select public.is_member()));
drop policy if exists "anggota ubah kontrak" on public.contracts;
create policy "anggota ubah kontrak" on public.contracts
  for update to authenticated
  using ((select public.is_member())) with check ((select public.is_member()));
drop policy if exists "admin hapus permanen kontrak" on public.contracts;
create policy "admin hapus permanen kontrak" on public.contracts
  for delete to authenticated using (deleted_at is not null and (select public.is_admin()));

-- ---------- Penyimpanan PDF (privat, maksimal 50 MB per file) ----------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('kontrak-pdf', 'kontrak-pdf', false, 52428800, array['application/pdf'])
on conflict (id) do update set
  public = false,
  file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;

create or replace function public.pdf_in_use(object_name text) returns boolean
language sql stable security definer set search_path = ''
as $$ select exists (select 1 from public.contracts
  where files @> jsonb_build_array(jsonb_build_object('id', regexp_replace(object_name, '\.pdf$', '')))) $$;
revoke execute on function public.pdf_in_use(text) from public, anon;
grant execute on function public.pdf_in_use(text) to authenticated;

drop policy if exists "anggota kelola pdf kontrak" on storage.objects;
drop policy if exists "anggota lihat pdf kontrak" on storage.objects;
create policy "anggota lihat pdf kontrak" on storage.objects
  for select to authenticated using (bucket_id = 'kontrak-pdf' and (select public.is_member()));
drop policy if exists "anggota unggah pdf kontrak" on storage.objects;
create policy "anggota unggah pdf kontrak" on storage.objects
  for insert to authenticated with check (bucket_id = 'kontrak-pdf' and (select public.is_member()));
drop policy if exists "admin timpa pdf kontrak" on storage.objects;
create policy "admin timpa pdf kontrak" on storage.objects
  for update to authenticated
  using (bucket_id = 'kontrak-pdf' and (select public.is_admin()))
  with check (bucket_id = 'kontrak-pdf' and (select public.is_admin()));
-- Anggota hanya bisa membuang unggahannya sendiri yang batal dipakai.
drop policy if exists "hapus pdf kontrak" on storage.objects;
create policy "hapus pdf kontrak" on storage.objects
  for delete to authenticated using (
    bucket_id = 'kontrak-pdf' and (
      (select public.is_admin())
      or ((select public.is_member()) and owner_id = (select auth.uid())::text and not public.pdf_in_use(name))
    )
  );

-- ---------- Kelola user (khusus admin) ----------
-- Membuat dan menghapus akun dilakukan Edge Function "kelola-user"; peran dan akses diatur di sini.
create or replace function public.list_users()
returns table (user_id uuid, email text, name text, role text, last_sign_in_at timestamptz)
language plpgsql stable security definer set search_path = ''
as $$
begin
  if not public.is_admin() then raise exception 'Hanya admin yang bisa melihat daftar user'; end if;
  return query select u.id, u.email::text, m.name, m.role, u.last_sign_in_at
    from auth.users u left join public.members m on m.user_id = u.id
    order by (m.user_id is null), lower(coalesce(nullif(m.name, ''), u.email));
end $$;

create or replace function public.log_member(uid uuid, act text, diff jsonb) returns void
language sql security definer set search_path = ''
as $$
  insert into public.history (user_id, user_name, tbl, row_id, title, action, changes)
  values (auth.uid(),
    coalesce((select nullif(name, '') from public.members where user_id = auth.uid()),
             (select email from auth.users where id = auth.uid()), 'Sistem'),
    'members', uid::text,
    coalesce((select nullif(name, '') from public.members where user_id = uid),
             (select email from auth.users where id = uid), uid::text), act, diff);
$$;

-- Admin tidak bisa menurunkan atau mencabut dirinya sendiri, jadi selalu tersisa minimal satu admin.
-- Tabel dikunci supaya dua admin tidak bisa saling mencabut pada saat yang sama.
create or replace function public.save_member(uid uuid, new_name text, new_role text) returns void
language plpgsql security definer set search_path = ''
as $$
declare
  o public.members;
  diff jsonb := '{}';
begin
  lock table public.members in share row exclusive mode;
  if not public.is_admin() then raise exception 'Hanya admin yang bisa mengelola user'; end if;
  if new_role is null or new_role not in ('admin', 'anggota') then raise exception 'Peran tidak valid'; end if;
  if coalesce(trim(new_name), '') = '' then raise exception 'Nama wajib diisi'; end if;
  if not exists (select 1 from auth.users where id = uid) then raise exception 'Akun tidak ditemukan'; end if;
  if uid = auth.uid() and new_role <> 'admin' then raise exception 'Anda tidak bisa menurunkan peran sendiri'; end if;
  select * into o from public.members where user_id = uid;
  insert into public.members (user_id, name, role) values (uid, trim(new_name), new_role)
    on conflict (user_id) do update set name = excluded.name, role = excluded.role;
  if o.user_id is null then
    perform public.log_member(uid, 'beri akses', jsonb_build_object('role', jsonb_build_array(null, new_role)));
    return;
  end if;
  if o.name <> trim(new_name) then diff := diff || jsonb_build_object('name', jsonb_build_array(o.name, trim(new_name))); end if;
  if o.role <> new_role then diff := diff || jsonb_build_object('role', jsonb_build_array(o.role, new_role)); end if;
  if diff <> '{}' then perform public.log_member(uid, 'ubah', diff); end if;
end $$;

create or replace function public.remove_member(uid uuid) returns void
language plpgsql security definer set search_path = ''
as $$
begin
  lock table public.members in share row exclusive mode;
  if not public.is_admin() then raise exception 'Hanya admin yang bisa mengelola user'; end if;
  if uid = auth.uid() then raise exception 'Anda tidak bisa mencabut akses sendiri'; end if;
  if exists (select 1 from public.members where user_id = uid) then
    perform public.log_member(uid, 'cabut akses', '{}');
    delete from public.members where user_id = uid;
  end if;
end $$;

create or replace function public.log_password_reset(uid uuid) returns void
language plpgsql security definer set search_path = ''
as $$
begin
  if not public.is_admin() then raise exception 'Hanya admin yang bisa mengelola user'; end if;
  perform public.log_member(uid, 'reset password', '{}');
end $$;

revoke execute on function public.log_member(uuid, text, jsonb) from public, anon, authenticated;
revoke execute on function public.list_users(), public.save_member(uuid, text, text),
  public.remove_member(uuid), public.log_password_reset(uuid) from public, anon;
grant execute on function public.list_users(), public.save_member(uuid, text, text),
  public.remove_member(uuid), public.log_password_reset(uuid) to authenticated;
