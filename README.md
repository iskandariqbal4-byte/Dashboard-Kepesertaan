# Dashboard Rekapan Bagian Kepesertaan

Mencatat link rekapan pekerjaan dan memantau masa aktif kontrak (PKS, CSR, MoU).

| Lokasi | Isi |
|---|---|
| `public/` | Versi online: login, data bersama di Supabase. Hanya folder ini yang dipublikasikan. |
| `supabase/setup.sql` | Tabel, aturan akses, dan penyimpanan PDF |
| `dashboard-rekapan-mandiri.html` | Versi lama: data tersimpan di browser masing-masing |

> Pastikan sudah ada izin kantor sebelum memasukkan data kontrak asli. Sebelum itu, pakai data contoh.

## Pemasangan

### 1. Supabase

1. Buat project di https://supabase.com, pilih region terdekat (misalnya Singapore).
2. Buka **SQL Editor**, tempel seluruh isi `supabase/setup.sql`, lalu **Run**.
3. Di pengaturan **Authentication**, matikan pendaftaran pengguna baru (*Allow new users to sign up*).
4. Di **Authentication > Users**, tambahkan akun (email dan password) untuk setiap orang.
5. Daftarkan akun itu sebagai anggota lewat **SQL Editor**:

   ```sql
   insert into public.members (user_id, name)
   select id, 'Nama Orang' from auth.users where email = 'email@contoh.com';
   ```

   Akun yang tidak ada di `members` tidak bisa melihat data apa pun. Untuk mencabut akses:

   ```sql
   delete from public.members
   where user_id = (select id from auth.users where email = 'email@contoh.com');
   ```

### 2. Konfigurasi

Isi `public/config.js` dengan Project URL dan kunci **publishable** (atau `anon`).
Kunci ini memang boleh terlihat publik karena data dilindungi login dan aturan akses.
**Jangan** pernah memasukkan kunci `secret` / `service_role`.

### 3. Cloudflare Pages

Hubungkan repo GitHub ini, lalu isi:

- Framework preset: **None**
- Build command: kosongkan
- Build output directory: **`public`**

Setiap push ke `main` akan memperbarui situs.

## Memindahkan data lama

1. Buka `dashboard-rekapan-mandiri.html` di browser yang biasa dipakai, klik **Cadangkan data**.
2. Masuk ke versi online, klik **Pulihkan data**, pilih file tadi.

Data dengan ID yang sama akan ditimpa untuk semua pengguna. Jangan simpan file cadangan di repo ini.

## Catatan

- Project Supabase gratis dijeda setelah 1 minggu tanpa aktivitas; aktifkan lagi dari dashboard Supabase.
- Cadangkan data secara rutin lewat tombol **Cadangkan data**.
- Semua anggota bisa menambah, mengubah, dan menghapus semua data.
