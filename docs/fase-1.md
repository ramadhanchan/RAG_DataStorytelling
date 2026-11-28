# Fase 1 — Productionize (lokal)

Tujuan: repo yang semula hanya "bisa `docker compose up`" dijadikan stack yang
tahan restart, bisa dipercaya statusnya, dan tidak membuka permukaan serangan
yang tidak perlu. **Kode aplikasi tidak diubah.**

## Perubahan

### 1. Container backend berjalan sebagai non-root

`backend/Dockerfile` membuat user `app` (UID/GID 1000) dan menutup proses dengan `USER app`.

Alasan: kalau ada RCE lewat LLM/prompt injection atau bug parsing CSV,
penyerang berada di dalam container sebagai root tanpa batas, dengan bind mount
`./data` yang bisa ditulis. Dengan non-root, blast radius-nya menyusut.

Konsekuensi yang harus disadari: bind mount `./data` harus dimiliki UID 1000,
jika tidak SQLite gagal menulis (`attempt to write a readonly database`).

`HF_HOME` dipindah dari `/root/.cache/huggingface` ke `/app/cache/huggingface`
karena user non-root tidak punya akses ke `/root`.

### 2. Healthcheck + restart policy

| Service | Probe | Alasan |
| --- | --- | --- |
| backend | `GET /health` (200) | endpoint statis, tidak bergantung Chroma |
| frontend | `GET /healthz` (nginx) | memastikan nginx melayani |
| chroma | `GET /api/v2/heartbeat` | liveness vector store |

`restart: unless-stopped` dipasang di semua service: container yang mati karena
OOM atau crash hidup kembali sendiri, tetapi tetap menghormati `docker compose stop`
(beda dengan `always`).

`depends_on` memakai `condition: service_healthy` untuk backend→frontend,
sehingga nginx tidak meneruskan request ke backend yang belum siap.

Catatan jujur: `depends_on` hanya berlaku saat start, bukan jaminan urutan
runtime. Ketahanan sebenarnya berasal dari `restart` policy.

### 3. Pemisahan network

```
internet ──▶ frontend-net ──▶ [frontend nginx] ──▶ backend-net ──▶ [backend] ──▶ [chroma]
```

- `backend` dan `chroma` memakai `expose`, bukan `ports`: tidak ada yang
  mendengarkan di host selain nginx di `:3000`.
- `chroma` hanya ada di `backend-net`, jadi tidak bisa dihubungi dari luar stack
  maupun dari container frontend.
- `frontend` sengaja berada di dua network karena `proxy_pass http://backend:8000`
  butuh resolusi DNS ke `backend`.

### 4. Batas resource dan log

- `deploy.resources.limits.memory`: backend 1536M, chroma 1024M, frontend 128M.
  Tujuannya mencegah satu service menghabiskan RAM host.
- `logging` dengan `max-size: 10m` dan `max-file: 3`: log dibatasi ~30 MB per
  service agar disk tidak penuh.

Catatan: `deploy.resources` dihormati oleh `docker compose` (non-swarm) untuk
batas memory. Untuk pembatasan CPU, nilai `cpus` juga didukung.

### 5. Timeout proxy

`frontend/nginx.conf` menaikkan `proxy_read_timeout` ke 180s. Panggilan ke
DeepSeek bisa melewati default 60s dan menghasilkan 504 tanpa alasan yang jelas
di sisi pengguna. `client_max_body_size` dinaikkan ke 20m untuk upload CSV.

### 6. Operasional

- `Makefile`: `make up|down|ps|logs|health|backup|restore`
- `scripts/backup.sh`: dump SQLite dengan `.backup` (bukan `cp`, karena copy
  database WAL yang sedang ditulis dapat menghasilkan file korup), arsipkan
  indeks Chroma, simpan checksum SHA-256, rotasi 7 hari.
- `scripts/restore.sh`: verifikasi checksum, hentikan stack, simpan kondisi
  sebelum restore, lalu ekstrak.

`.env` tidak ikut dibackup karena berisi API key.

## Verifikasi

```bash
make config            # sintaks compose valid
make up
make ps                # semua service "healthy"
make health            # frontend + backend + chroma + uid backend != 0
make backup            # menghasilkan backups/rag_<stamp>.tar.gz + .sha256
```

## Jebakan yang ditemui saat implementasi

1. **`data/` dimiliki root.** Sisa run sebelumnya sebagai root. Gejalanya menipu:
   `/health` tetap 200 dan container terlihat `healthy`, tetapi penulisan gagal
   (`attempt to write a readonly database`, Chroma `Permission denied`).
   Perbaiki tanpa sudo, karena daemon Docker berjalan sebagai root:

   ```bash
   docker run --rm -v "$PWD/data:/data" alpine:3 sh -c 'chown -R 1000:1000 /data'
   ```

2. **`hf-cache` di `/root/.cache`.** Tidak dapat ditulis user non-root, model
   gagal diunduh. Sudah dipindah ke `/app/cache/huggingface` via `HF_HOME`.

3. **Frontend butuh dua network.** Kalau hanya `frontend-net`, `proxy_pass` gagal
   resolve nama `backend`.

4. **Image chroma tidak punya `python`, `curl`, atau `wget`.** Healthcheck yang
   memakai tool tersebut selalu gagal dan statusnya tertahan di `health: starting`.
   Satu-satunya yang tersedia adalah `bash`, sehingga probe memakai `/dev/tcp`.

5. **`CMD-SHELL` menjalankan `/bin/sh` (dash), bukan bash.** `/dev/tcp` tidak ada
   di dash. Healthcheck harus `CMD ["bash","-c", ...]` agar berfungsi.

6. **`npm install` vs `npm ci`.** Frontend kini memakai `npm ci` dengan
   `package-lock.json` agar build reproducible. `npm audit` melaporkan 10
   kerentanan (2 critical) — perlu ditinjau terpisah, tidak diubah di fase ini
   karena berisiko memecah build.

## Hasil verifikasi (benar-benar dijalankan)

| Uji | Hasil |
| --- | --- |
| `docker compose config` | valid |
| build backend + frontend | sukses |
| `docker compose ps` | backend, chroma, frontend semua `healthy` |
| `id` di container backend | `uid=1000(app)`, bukan root |
| tulis SQLite sebagai `app` | OK |
| tulis indeks Chroma sebagai `app` | OK |
| upload CSV lewat proxy nginx | `successful_rows: 174` |
| `make backup` | arsip 2,1 MB + checksum |
| hapus data → `make restore` | 174 baris kembali utuh |
| `.env` di dalam arsip backup | tidak ada |
| port 8000 di host | tertutup, hanya `:3000` |


## Yang belum dikerjakan (Fase 2–3)

- Caddy + TLS, deploy ke VM
- CI/CD (`.github/workflows`)
- Prometheus + Grafana + alerting
- Backup offsite (rclone ke B2/Drive)
- Secret management di luar `.env` polos
