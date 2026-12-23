# Dashboard Rekapan Bagian Kepesertaan

Mencatat link rekapan pekerjaan dan memantau masa aktif kontrak (PKS, CSR, MoU).

| Lokasi | Isi |
|---|---|
| `public/` | Versi online: login, data bersama di Supabase. Hanya folder ini yang dipublikasikan. |
| `supabase/setup.sql` | Tabel, peran, riwayat, aturan akses, dan penyimpanan PDF |
| `supabase/telegram.sql` | Pengingat kontrak lewat Telegram (opsional) |
| `supabase/functions/kelola-user/` | Fungsi server untuk membuat, mereset, dan menghapus akun |
| `wrangler.jsonc` | Konfigurasi deploy Cloudflare |
| `dashboard-rekapan-mandiri.html` | Versi lama: data tersimpan di browser masing-masing |

> Pastikan sudah ada izin kantor sebelum memasukkan data kontrak asli. Sebelum itu, pakai data contoh.

## Pemasangan

### 1. Supabase

1. Buat project di https://supabase.com, pilih region terdekat (misalnya Singapore).
2. Buka **SQL Editor**, tempel seluruh isi `supabase/setup.sql`, lalu **Run**.
3. Di pengaturan **Authentication**, matikan pendaftaran pengguna baru (*Allow new users to sign up*).
4. Di **Authentication > Users**, buat akun untuk admin pertama (centang *Auto Confirm User*).
5. Daftarkan akun itu sebagai anggota lewat **SQL Editor**:

   ```sql
   insert into public.members (user_id, name)
   select id, 'Nama Orang' from auth.users where email = 'email@contoh.com';
   ```

   Lalu jadikan **admin**:

   ```sql
   update public.members set role = 'admin'
   where user_id = (select id from auth.users where email = 'email@contoh.com')
   returning *;
   ```

   Akun yang tidak ada di `members` tidak bisa melihat data apa pun.
   User berikutnya cukup ditambahkan dari menu **Kelola user** di dashboard.

6. Pasang fungsi server untuk menu **Kelola user**:
   1. Buka **Edge Functions > Deploy a new function > Via Editor**.
   2. Beri nama persis `kelola-user`, ganti seluruh kode contohnya dengan isi `supabase/functions/kelola-user/index.ts`, lalu deploy.
   3. Di pengaturan fungsi itu, matikan **Verify JWT**. Pemeriksaan admin dilakukan di dalam kodenya sendiri.

   Kalau akhiran URL-nya bukan `kelola-user` (Supabase bisa memberi nama acak), tulis akhiran itu di `userFunction` pada `public/config.js`.

   Tidak ada kunci rahasia yang perlu diisi; Supabase menyediakannya otomatis di server.

### 2. Konfigurasi

Isi `public/config.js` dengan Project URL dan kunci **publishable** (atau `anon`).
Kunci ini memang boleh terlihat publik karena data dilindungi login dan aturan akses.
**Jangan** pernah memasukkan kunci `secret` / `service_role`.

### 3. Cloudflare

Buat project **Workers** dari repo GitHub ini dengan deploy command `npx wrangler deploy`.
Folder yang dipublikasikan sudah diatur di `wrangler.jsonc`. Aktifkan alamat **workers.dev** di tab **Domains**.
Setiap push ke `main` akan memperbarui situs.

## Memperbarui versi yang sudah berjalan

Urutannya penting: **database dulu, baru situs.**

1. Klik **Cadangkan data** di dashboard.
2. Jalankan seluruh isi `supabase/setup.sql` terbaru di SQL Editor. Data lama tidak dihapus.
3. Tentukan admin (lihat bagian Supabase di atas).
4. Baru gabungkan kode ke `main`.

## Pengingat Telegram (opsional)

Mengirim pesan saat kontrak tersisa 60, 30, dan 7 hari, serta pada hari berakhirnya, sekitar pukul 08.00 WIB.
Hanya untuk kontrak dengan tindak lanjut *Belum diproses* atau *Negosiasi*.
Isi pesan: judul, tanggal berakhir, dan PIC. Nilai kontrak tidak dikirim, tetapi judul tetap keluar ke Telegram, jadi pastikan diizinkan.

1. Di Telegram, buka **@BotFather**, kirim `/newbot`, lalu simpan token-nya.
2. Buat grup, masukkan bot, lalu kirim `/start` di grup itu.
3. Buka `https://api.telegram.org/bot<TOKEN>/getUpdates` di browser dan cari `"chat":{"id":...}`. ID grup biasanya diawali tanda minus.
4. Di Supabase, aktifkan **Integrations > Vault**, lalu tambahkan dua secret: `telegram_bot_token` dan `telegram_chat_id`.
5. Jalankan `supabase/telegram.sql` di SQL Editor.
6. Di dashboard, buka **Pengaturan > Pengingat Telegram**, lalu klik **Kirim pesan uji**.

Jangan menaruh token di repo atau di chat. Untuk mematikan: `select cron.unschedule('pengingat-kontrak');`

## Memindahkan data lama

1. Buka `dashboard-rekapan-mandiri.html` di browser yang biasa dipakai, klik **Cadangkan data**.
2. Masuk ke versi online sebagai **admin**, klik **Pulihkan data**, pilih file tadi.

Data dengan ID yang sama akan ditimpa untuk semua pengguna. Jangan simpan file cadangan di repo ini.

## Catatan

- Project Supabase gratis dijeda setelah 1 minggu tanpa aktivitas; aktifkan lagi dari dashboard Supabase.
- Cadangkan data secara rutin lewat tombol **Cadangkan data**.
- Semua anggota bisa menambah, mengubah, dan memindahkan data ke Sampah. Hanya **admin** yang bisa menghapus permanen dan memulihkan cadangan.
- Lampiran PDF yang dihapus lewat **Ubah** hanya disembunyikan; bisa dikembalikan dari formulir yang sama.
- Riwayat perubahan dicatat database dan tidak ikut dalam file cadangan.
- Lupa password: admin membuka **Kelola user > Reset password**, lalu mengirim password barunya ke orang tersebut.
