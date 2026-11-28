# Checkpoint — Langkah Berikutnya

Status saat dokumen ini dibuat: Fase 1–4 selesai, ter-push ke `main`, CI hijau.
Yang belum dikerjakan butuh sumber daya di luar laptop (server, domain, token bot).

Ringkasan lengkap ada di `docs/fase-1.md`, `docs/fase-2.md`, `docs/fase-3.md`.
Dokumen ini hanya berisi **apa yang belum, urutannya, dan cara memverifikasi**.

---

## 0. Keputusan yang harus diambil dulu

Belum ada target deploy, jadi langkah 1 tidak bisa dimulai. Pilih satu:

| Opsi | RAM | Catatan |
| --- | --- | --- |
| Oracle Cloud Always Free (ARM Ampere) | 24 GB | Paling pas, gratis permanen. Butuh kartu verifikasi; pendaftaran bisa ditolak |
| Laptop lama (8 GB) | 8 GB | Harus nyala 24 jam. Kalau CGNAT, pakai Cloudflare Tunnel |
| VPS berbayar 2–4 GB | 2–4 GB | Jalan, tapi bayar |
| AWS free tier t2.micro | 1 GB | **Tidak akan jalan** — torch + sentence-transformers + Chroma ±1,5 GB |

Konsekuensi ARM: image harus dibuild di mesin itu. Jangan build di laptop x86
lalu push, hasilnya tidak akan jalan.

---

## 1. Deploy pertama ke server (paling penting)

Belum ada satu pun deployment nyata. Ini yang membuat kalimat "saya pernah
deploy ke production" jadi benar.

**Di server:**

```bash
git clone https://github.com/ramadhanchan/RAG_DataStorytelling.git /opt/rag-datastorytelling
cd /opt/rag-datastorytelling

cp .env.example .env                  # isi DEEPSEEK_API_KEY
cp deploy/.env.prod.example deploy/.env.prod
# isi DOMAIN dan ACME_EMAIL

# wajib: ownership data, kalau tidak SQLite gagal menulis
docker run --rm -v "$PWD/data:/data" alpine:3 sh -c 'chown -R 1000:1000 /data'

bash deploy/deploy.sh
```

**DNS harus mengarah ke server SEBELUM deploy.** Caddy meminta sertifikat
Let's Encrypt saat start; kalau DNS belum merambat, penerbitan gagal.

```bash
sudo ufw allow 22/tcp && sudo ufw allow 80,443/tcp && sudo ufw allow 443/udp
```

**Lalu isi GitHub Secrets** (Settings → Secrets → Actions) agar deploy
otomatis berjalan: `DEPLOY_HOST`, `DEPLOY_USER`, `DEPLOY_SSH_KEY`,
`DEPLOY_PATH`, `DEPLOY_KNOWN_HOSTS`.

Verifikasi:

```bash
curl -I https://DOMAIN                     # 200 + strict-transport-security
curl -s https://DOMAIN/api/ingests | head -c 200
docker compose -f docker-compose.yml -f deploy/docker-compose.prod.yml ps
systemctl list-timers rag-backup.timer     # kalau timer dipasang
```

---

## 2. Alert Telegram (kecil, cepat)

Belum pernah kirim pesan sungguhan; yang teruji baru config valid.

```bash
cp monitoring/.env.example monitoring/.env
# isi TELEGRAM_BOT_TOKEN (dari @BotFather) dan TELEGRAM_CHAT_ID
bash scripts/render-alertmanager.sh

docker compose -f docker-compose.yml -f deploy/docker-compose.prod.yml \
  -f monitoring/docker-compose.monitoring.yml up -d alertmanager
```

Uji kirim tanpa menunggu alert asli:

```bash
docker compose exec alertmanager amtool alert add test \
  alertname=TestUji severity=warning --annotation=summary="tes"
```

Kalau pesan masuk Telegram, berarti jalur notifikasi benar.

---

## 3. Backup offsite

Sekarang masih lokal — disk mati berarti backup ikut hilang.

```bash
rclone config          # pilih Backblaze B2 (10 GB gratis) atau Google Drive
rclone copy backups/ b2:rag-backup --include 'rag_*.tar.gz*'
```

Tambahkan baris itu ke `scripts/backup.sh` setelah langkah arsip, lalu uji:
hapus satu arsip lokal, jalankan `rclone copy` balik, dan pastikan bisa
restore.

`.env` **jangan** ikut ke bucket — isinya API key.

---

## 4. Tinjau 10 kerentanan npm

`npm ci` melaporkan 10 kerentanan (3 moderate, 5 high, 2 critical) di frontend.
Sengaja belum disentuh karena `npm audit fix --force` bisa memecah build.

```bash
cd frontend
npm audit                  # lihat detail
npm audit fix              # tanpa --force dulu
npm test && npm run build  # pastikan masih hijau
```

Kalau perbaikan butuh breaking change, catat keputusannya daripada memaksa.

---

## 5. Pekerjaan lanjutan yang menaikkan nilai portofolio

Tidak mendesak, tapi ini yang membedakan "bisa docker compose" dari
"bisa mengoperasikan sistem":

- **Metrik bisnis**: jumlah ingest, ukuran dataset, biaya token DeepSeek per
  hari. Sudah ada fondasinya di `backend/app/metrics.py`.
- **Dashboard per-endpoint**: latensi `/api/upload/csv` vs `/api/chat`.
- **Retensi data**: `data/chroma` dan SQLite tumbuh terus; perlu kebijakan.
- **Multi-worker uvicorn**: sekarang 1 worker. Perlu diuji sebelum dinaikkan,
  karena `SESSIONS` di `api.py` adalah dict in-memory — dengan >1 worker,
  riwayat sesi akan tidak konsisten. Ini bug laten, bukan sekadar konfigurasi.
- **Test untuk `deploy.sh`** di CI memakai container, bukan hanya dijalankan manual.

---

## Jebakan yang sudah terbukti, jangan diulang

| Jebakan | Akibat | Solusi |
| --- | --- | --- |
| `data/` dimiliki root | `attempt to write a readonly database`, tapi `/health` tetap 200 | `chown` lewat container alpine |
| Health check hanya cek proses hidup | container "healthy" padahal DB tidak bisa ditulis | uji tulis nyata, bukan hanya `/health` |
| Rasio dibagi limit `0` | `inf`, alert menyala untuk container tanpa limit | filter `limit > 0` |
| `$value` rasio diformat `%.0f` | pesan alert "0%" padahal 37% | kalikan 100 di ekspresi |
| Rollback pakai "image sebelum build" | rollback mengembalikan versi yang juga rusak | simpan `:last-good` |
| `env_file` wajib | clone bersih gagal di CI | `required: false` |
| cAdvisor lama + Docker 29 | container tidak terdeteksi | v0.55.1 + `--containerd` |
| Uji rate limit berurutan | 429 tidak pernah muncul, salah kesimpulan | kirim paralel |
| Rate limit di belakang Caddy | semua pengguna berbagi satu IP | `real_ip_header X-Forwarded-For` |
| `SESSIONS` dict in-memory | riwayat sesi kacau bila worker >1 | pindahkan ke SQLite/Redis sebelum scale |

---

## Kalau ingin melanjutkan di sesi baru

Buka `~/Dokumen/mauweb/RAG_DataStorytelling`, lalu sebutkan:

> Lanjutkan dari `docs/lanjutan.md`, mulai langkah [nomor].

Semua konteks keputusan ada di `docs/fase-*.md`; tidak perlu menjelaskan ulang.
