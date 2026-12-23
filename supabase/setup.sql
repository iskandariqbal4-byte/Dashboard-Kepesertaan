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

-- rev naik setiap perubahan, dipakai aplikasi untuk mendeteksi dua orang mengubah data yang sama.
create or replace function public.touch_row() returns trigger
language plpgsql set search_path = ''
as $$
begin
  new.rev := old.rev + 1;
  new.created_at := old.created_at;
  new.updated_at := now();
  new.updated_by := auth.uid();
  return new;
end $$;

drop trigger if exists links_touch on public.links;
create trigger links_touch before update on public.links
  for each row execute function public.touch_row();
drop trigger if exists contracts_touch on public.contracts;
create trigger contracts_touch before update on public.contracts
  for each row execute function public.touch_row();

-- ---------- Aturan akses ----------
alter table public.members enable row level security;
alter table public.links enable row level security;
alter table public.contracts enable row level security;

revoke all on public.members, public.links, public.contracts from anon, authenticated;
grant select on public.members to authenticated;
grant select, insert, update, delete on public.links, public.contracts to authenticated;
revoke execute on function public.is_member() from public, anon;
grant execute on function public.is_member() to authenticated;

drop policy if exists "lihat keanggotaan sendiri" on public.members;
create policy "lihat keanggotaan sendiri" on public.members
  for select to authenticated using (user_id = (select auth.uid()));

drop policy if exists "anggota kelola link" on public.links;
create policy "anggota kelola link" on public.links
  for all to authenticated
  using ((select public.is_member())) with check ((select public.is_member()));

drop policy if exists "anggota kelola kontrak" on public.contracts;
create policy "anggota kelola kontrak" on public.contracts
  for all to authenticated
  using ((select public.is_member())) with check ((select public.is_member()));

-- ---------- Penyimpanan PDF (privat, maksimal 50 MB per file) ----------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('kontrak-pdf', 'kontrak-pdf', false, 52428800, array['application/pdf'])
on conflict (id) do update set
  public = false,
  file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "anggota kelola pdf kontrak" on storage.objects;
create policy "anggota kelola pdf kontrak" on storage.objects
  for all to authenticated
  using (bucket_id = 'kontrak-pdf' and (select public.is_member()))
  with check (bucket_id = 'kontrak-pdf' and (select public.is_member()));
