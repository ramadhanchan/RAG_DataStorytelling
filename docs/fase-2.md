# Fase 2 — Deploy, TLS, dan Backup Terjadwal

Fase ini menjadikan aplikasi bisa diakses dari internet lewat HTTPS, dengan satu
pintu masuk, dan backup yang berjalan sendiri.

**Kode aplikasi tidak diubah.** Semua tambahan ada di `deploy/`.

## Pilih target

| Opsi | RAM | Verdict |
| --- | --- | --- |
| Oracle Cloud Always Free (ARM Ampere) | 24 GB | Paling pas. Gratis permanen, butuh kartu untuk verifikasi |
| Laptop lama (8 GB) | 8 GB | Bisa, tapi harus nyala 24 jam + IP rumah |
| AWS free tier t2.micro | 1 GB | **Tidak akan jalan.** torch + sentence-transformers + Chroma butuh ±1,5 GB |
| VPS berbayar 2–4 GB | 2–4 GB | Jalan, tapi bayar |

Batas memori di `docker-compose.yml` (backend 1536M, chroma 1024M) sengaja
dipasang agar container gagal terkontrol, bukan membuat host OOM.

### Kalau IP rumah kena CGNAT

Port 80/443 tidak bisa dibuka dari luar. Jangan buang waktu port forwarding.
Pakai Cloudflare Tunnel — keluar koneksi dari server, tidak perlu inbound:

```bash
cloudflared tunnel login
cloudflared tunnel create rag
cloudflared tunnel route dns rag rag.namamu.dev
cloudflared tunnel run --url http://localhost:80 rag
```

Dengan cara ini Caddy tetap di dalam, tetapi TLS ditangani Cloudflare, jadi
`DOMAIN` di Caddy sebaiknya diganti ke `:80` supaya tidak minta sertifikat
ganda. Ini kompromi yang harus disadari: header keamanan Caddy masih jalan,
tetapi TLS berhenti di Cloudflare.

## Langkah deploy

```bash
# di server
git clone <repo> /opt/rag-datastorytelling
cd /opt/rag-datastorytelling

cp .env.example .env                 # isi DEEPSEEK_API_KEY
cp deploy/.env.prod.example deploy/.env.prod
$EDITOR deploy/.env.prod             # isi DOMAIN dan ACME_EMAIL

# ownership data (wajib, lihat catatan Fase 1)
docker run --rm -v "$PWD/data:/data" alpine:3 sh -c 'chown -R 1000:1000 /data'

bash deploy/deploy.sh
```

DNS: arahkan `A` record `DOMAIN` ke IP publik server **sebelum** menjalankan
deploy, karena Caddy meminta sertifikat Let's Encrypt saat start. Kalau DNS
belum merambat, penerbitan sertifikat gagal dan Caddy akan mencoba ulang.

Firewall minimal:

```bash
sudo ufw allow 22/tcp
sudo ufw allow 80,443/tcp
sudo ufw allow 443/udp     # HTTP/3
sudo ufw enable
```

Port 3000 dan 8000 **tidak** dibuka. Di overlay produksi, frontend bahkan tidak
lagi dipublikasikan ke host.

## Cara kerja `deploy/deploy.sh`

1. Validasi konfigurasi compose
2. Cek ketersediaan image `:last-good` (target rollback)
3. Build image baru
4. Naikkan stack
5. Tunggu semua service berstatus `healthy` (maks 180s)
6. Jika sehat: tandai image sebagai `:last-good`
   Jika gagal: kembalikan `:last-good` ke `:latest`, recreate, verifikasi

Poin penting yang sempat salah di versi pertama: rollback tidak boleh memakai
"image sebelum build". Image itu bisa saja versi yang sudah rusak dari deploy
sebelumnya yang gagal, sehingga rollback mengembalikan bug yang sama. Yang
disimpan harus **image terakhir yang benar-benar lolos health check**.

## Backup terjadwal

```bash
# uji manual dulu
make backup

# lalu pasang timer
sudo cp deploy/systemd/rag-backup.* /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now rag-backup.timer
systemctl list-timers rag-backup.timer
```

Sesuaikan `WorkingDirectory` di `rag-backup.service` bila repo tidak di
`/opt/rag-datastorytelling`.

**Backup lokal bukan backup.** Kalau disk mati, arsip ikut hilang. Tambahkan
salinan offsite, misalnya rclone ke Backblaze B2 (10 GB gratis):

```bash
rclone copy backups/ b2:rag-backup --include 'rag_*.tar.gz*'
```

`.env` sengaja tidak ikut arsip karena berisi API key. Simpan kredensial di
tempat terpisah (password manager), bukan di bucket yang sama.

## Verifikasi yang sudah dijalankan (lokal, `DOMAIN=localhost`)

| Uji | Hasil |
| --- | --- |
| `docker compose config` overlay | valid |
| frontend publikasi port di overlay | terhapus, hanya Caddy yang publish 80/443 |
| HTTPS | HTTP/2 200 |
| redirect HTTP→HTTPS | `308 Permanent Redirect` |
| header HSTS / nosniff / frame-options | ada |
| header `Server` | disembunyikan |
| `GET /api/ingests` lewat TLS | 200, `Cache-Control: no-store` |
| `deploy.sh` deploy sehat | sukses, `:last-good` tercatat |
| `deploy.sh` dengan image rusak | rollback ke `:last-good` berhasil |
| layanan setelah rollback | `/` 200, `/api/ingests` 200, `/healthz` `ok` |

Catatan: pada `localhost`, Caddy memakai CA internalnya sendiri, bukan
Let's Encrypt. Di domain asli penerbitan otomatis dan tidak perlu konfigurasi
tambahan selain DNS + email.

## Yang belum dikerjakan (Fase 3)

- CI/CD GitHub Actions (build → test → push → deploy via SSH)
- Monitoring: Prometheus + node_exporter + Grafana, alert Telegram
- Secret management di luar `.env` polos
- Rate limiting di Caddy untuk endpoint `/api/chat` (biaya LLM)
