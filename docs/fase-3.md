# Fase 3 — CI/CD dan Observability

## Yang ditambahkan

| File | Fungsi |
| --- | --- |
| `.github/workflows/ci.yml` | test backend, test+build frontend, validasi compose & Caddyfile |
| `.github/workflows/deploy.yml` | deploy ke server via SSH setelah CI sukses di `main` |
| `monitoring/docker-compose.monitoring.yml` | Prometheus, Alertmanager, Grafana, node-exporter, cAdvisor |
| `monitoring/prometheus.yml` | scrape config |
| `monitoring/alerts.yml` | 4 alert rule |
| `monitoring/alerts.test.yml` | unit test alert rule (promtool) |
| `monitoring/grafana/` | datasource + dashboard provisioning |
| `scripts/render-alertmanager.sh` | substitusi token Telegram ke config |
| `backend/requirements-dev.txt` | pytest & httpx, terpisah dari image produksi |

## CI

Tiga job berjalan paralel:

1. **backend** — torch CPU dipasang dari index PyTorch lebih dulu. Kalau
   `requirements.txt` dipasang langsung, pip menarik build CUDA berukuran
   gigabyte dan job kehabisan waktu/disk.
2. **frontend** — `npm ci`, `npm test`, `npm run build`.
3. **compose** — `docker compose config` untuk basis dan overlay, plus
   `caddy validate`.

Deploy hanya dipicu `workflow_run` setelah CI sukses, jadi tidak ada deploy
dari commit yang gagal test.

## Deploy via SSH

Secret yang dibutuhkan (Settings → Secrets → Actions):

| Secret | Isi |
| --- | --- |
| `DEPLOY_HOST` | hostname/IP server |
| `DEPLOY_USER` | user SSH |
| `DEPLOY_SSH_KEY` | private key (tanpa passphrase) |
| `DEPLOY_PATH` | path repo di server, mis. `/opt/rag-datastorytelling` |
| `DEPLOY_KNOWN_HOSTS` | (disarankan) output `ssh-keyscan -H host` |

`DEPLOY_KNOWN_HOSTS` sebaiknya diisi. Tanpa itu workflow jatuh ke
`ssh-keyscan` saat runtime, yang tetap rentan MITM pada koneksi pertama.
Ini kompromi yang disadari, bukan best practice.

Hak akses di server: user deploy butuh akses ke `docker` (grup `docker`,
setara root) dan izin tulis ke `DEPLOY_PATH`. Itu artinya user tersebut
praktis root — jangan pakai user itu untuk hal lain.

## Monitoring

```bash
cp monitoring/.env.example monitoring/.env
$EDITOR monitoring/.env          # isi password Grafana & kredensial Telegram
bash scripts/render-alertmanager.sh

docker compose -f docker-compose.yml -f deploy/docker-compose.prod.yml \
  -f monitoring/docker-compose.monitoring.yml up -d
```

Prometheus (`:9090`) dan Grafana (`:3001`) sengaja di-bind ke `127.0.0.1`.
Akses dari laptop lewat SSH tunnel:

```bash
ssh -L 3001:localhost:3001 -L 9090:localhost:9090 user@server
```

Dashboard `RAG DataStorytelling — Overview` otomatis ter-provision: RAM host,
disk tersisa, jumlah container hidup, RAM per container, target UP, CPU host.

### Alert

| Alert | Kondisi | Severity |
| --- | --- | --- |
| `HostMemoryHigh` | RAM > 90% selama 10m | warning |
| `HostDiskAlmostFull` | disk < 10% selama 15m | critical |
| `ContainerDown` | container tidak terlihat > 2m selama 5m | critical |
| `ContainerMemoryNearLimit` | > 85% dari limit selama 10m | warning |

Rule diuji dengan `promtool test rules`, bukan hanya "kelihatannya benar":

```bash
docker run --rm \
  -v "$PWD/monitoring/alerts.yml:/etc/prometheus/alerts.yml:ro" \
  -v "$PWD/monitoring/alerts.test.yml:/etc/prometheus/alerts.test.yml:ro" \
  --entrypoint promtool prom/prometheus:v3.1.0 \
  test rules /etc/prometheus/alerts.test.yml
```

## Bug yang ditemukan saat implementasi Fase 3

Semua ini ditemukan karena dijalankan, bukan karena dibaca.

### 1. Rasio memori `inf` memicu alert palsu

Ekspresi awal membagi pemakaian memori dengan limit. Container tanpa batas
memori punya `container_spec_memory_limit_bytes = 0`, sehingga hasilnya
`inf`. Karena `inf > 85` bernilai benar, alert menyala untuk container yang
justru **tidak dibatasi** — kebalikan dari tujuan alert.

Perbaikan: bagi hanya dengan limit yang `> 0`.

### 2. Label `enabled: "false"` tidak mematikan alert

Saya menulis label `enabled: "false"` pada alert `BackendMetricsMissing`
seolah itu saklar. Prometheus tidak mengenal mekanisme itu — label hanyalah
metadata. Akibatnya alert terus `firing`, dan alert yang selalu menyala akan
diabaikan orang. Alert tersebut dihapus, diganti komentar penjelas.

### 3. cAdvisor buta terhadap Docker 29

Docker 29 memakai containerd image store. cAdvisor v0.51.0 gagal membaca
`/var/lib/docker/image/overlayfs/layerdb` (path-nya sudah tidak ada) dan hanya
menghasilkan 1 seri `container_last_seen{id="/"}`. Tanpa perbaikan, panel
"RAM per container" kosong dan `ContainerDown` tidak akan pernah akurat.

Perbaikan: cAdvisor `v0.55.1` + `--containerd=/run/containerd/containerd.sock`.
Verifikasi: 9 dari 9 container terdeteksi dengan label `name` benar.

### 4. Alertmanager menolak start karena receiver tanpa nama

Config sementara berisi `receiver: null`, yang diterjemahkan YAML menjadi
`name: ""`. Alertmanager menolak: `missing name in receiver`, container
restart berulang.

### 5. `promtool` menangkap ekspektasi label yang kurang

Test awal mengharapkan label hanya `severity`, padahal hasil nyata juga
membawa `fstype` dan `mountpoint`. Ini kesalahan test, bukan kesalahan rule —
tetapi baru terlihat karena test dijalankan.

### 6. `ContainerDown` butuh waktu tunggu lebih lama di test

`for: 5m` tidak terpenuhi pada `eval_time: 15m`. Test disesuaikan agar
mengevaluasi di `19m`.

## Hasil verifikasi

| Uji | Hasil |
| --- | --- |
| Test backend (pytest) | 29 passed |
| Test frontend (vitest) | 10 passed |
| `promtool check config` | valid, 4 rule |
| `promtool test rules` | SUCCESS |
| `caddy validate` | valid |
| Target Prometheus | prometheus, node, cadvisor = `up` |
| Target `backend` | `down` — `/metrics` belum ada di aplikasi |
| Container terdeteksi cAdvisor | 9/9 |
| RAM nyata backend | ±44 MB |
| Alert aktif setelah perbaikan | 0 (semua `inactive`) |
| Grafana datasource → Prometheus | bekerja (query RAM mengembalikan nilai) |
| Dashboard ter-provision | `RAG DataStorytelling — Overview` |

## Keterbatasan yang jujur

- **Alert Telegram belum diuji kirim sungguhan** karena tidak ada token bot.
  Yang teruji: config valid dan diterima Alertmanager.
- **`workflow_run` deploy belum pernah jalan** karena repo belum berada di
  GitHub dengan secret terisi.
- **`set_real_ip_from` memakai rentang bridge Docker** (172.16/12, 10/8,
  192.168/16). Kalau Caddy dipindah keluar mesin yang sama, rentangnya harus
  disesuaikan, kalau tidak semua pengguna berbagi satu kuota rate limit.

---

# Penyempurnaan: metrik aplikasi dan rate limit

Dua lubang dari Fase 3 ditutup di sini.

## 1. Aplikasi sekarang punya `/metrics`

Sebelumnya Prometheus hanya bisa memantau resource host/container. Sekarang
aplikasi mengekspos metriknya sendiri (`backend/app/metrics.py`):

| Metrik | Tipe | Arti |
| --- | --- | --- |
| `rag_chat_requests_total{mode}` | counter | request chat per mode: `deepseek`, `local-fallback`, `no-match`, `empty` |
| `rag_chat_duration_seconds` | histogram | durasi `/api/chat` |
| `rag_llm_requests_total{outcome}` | counter | `success`, `error`, `skipped` |
| `rag_llm_duration_seconds` | histogram | durasi panggilan DeepSeek |
| `rag_ingest_rows_total` | counter | baris CSV yang berhasil di-ingest |

`metrics_enabled=false` mematikan endpoint (mengembalikan 404). Endpoint ini
tidak dipublikasikan keluar; Prometheus mengambilnya lewat network internal.

Target `backend` di Prometheus kini `up`. Tiga alert baru ditambahkan dan
masing-masing punya unit test:

| Alert | Kondisi |
| --- | --- |
| `LLMFailureRateHigh` | > 25% panggilan DeepSeek gagal selama 10m |
| `ChatLatencySlow` | p95 `/api/chat` > 20s selama 10m |
| `ChatEndpointSilent` | tidak ada request chat 30m padahal kemarin ada |

Dashboard mendapat tiga panel baru: request per mode, hasil panggilan LLM,
dan p50/p95/p99 latensi chat.

## 2. Rate limit pada `/api/chat`

`/api/chat` memanggil DeepSeek, jadi setiap request berbiaya uang. Batasnya
dipasang di nginx, bukan Caddy:

```nginx
limit_req_zone $binary_remote_addr zone=chat:10m rate=12r/m;
location = /api/chat {
    limit_req zone=chat burst=5 nodelay;
    limit_req_status 429;
}
```

**Kenapa nginx, bukan Caddy.** Modul `rate_limit` Caddy bukan bagian dari
distribusi standar. Sudah diperiksa dengan `caddy list-modules` pada
`caddy:2-alpine`: tidak ada. Image alternatif hanya tersedia dari registry
komunitas, yang tidak pantas dipakai untuk portofolio. `limit_req` nginx
adalah modul bawaan dan sudah ada di image yang dipakai.

**Jebakan yang harus disadari.** Di belakang Caddy, `$remote_addr` adalah IP
Caddy, bukan IP klien. Tanpa `real_ip_header X-Forwarded-For`, seluruh
pengguna berbagi satu kuota dan satu orang bisa memblokir semua orang.
`set_real_ip_from` diset ke rentang bridge Docker.

## Verifikasi penyempurnaan

| Uji | Hasil |
| --- | --- |
| Test backend | **35 passed** (29 lama + 6 metrik baru) |
| `promtool test rules` | SUCCESS, **7 rule** |
| Target Prometheus | backend, cadvisor, node, prometheus = **semua `up`** |
| `/metrics` | 4.133 byte, metrik `rag_*` tersedia |
| `metrics_enabled=false` | 404 |
| Pipeline nyata | counter 54 → 56 setelah 2 request chat sungguhan |
| Latensi terekam | p95 **19.5s** (sesuai durasi request asli ±18s) |
| Outcome LLM | `success` 56 |
| Rate limit burst paralel | 20 request → **14× `429`**, 6 lolos |
| Konfigurasi nginx aktif | `nginx -T` memuat `limit_req_zone`, `limit_req`, `real_ip_header` |

## Bug yang ditemukan pada penyempurnaan ini

### 7. Pesan alert menampilkan "0%" untuk rasio 37%

Sama seperti bug `inf` sebelumnya: `$value` adalah rasio (0.37), dan
`printf "%.0f"` mencetaknya sebagai `0`. Alert menyala dengan benar tetapi
pesan yang dikirim ke Telegram menyesatkan. Perbaikan: kalikan dengan 100 di
dalam ekspresi, bukan di template.

### 8. Prefiks metrik `rag_` bertabrakan dengan label `rag` di Grafana

Proyek compose bernama `rag-datastorytelling`, dan Grafana menyimpan folder
bernama `RAG`. Ini bukan bug, tetapi saat membaca dashboard perlu dibedakan
antara metrik aplikasi (`rag_*`) dan container (`container_*`).

### 9. Metodologi uji rate limit sempat salah

Uji berurutan tidak pernah memicu 429 karena `rate=12r/m` berarti satu token
per 5 detik, sementara setiap request memakan 4 detik — token terus terisi
ulang. Uji yang benar mengirim request **paralel** agar jatuh di jendela yang
sama. Hasil: 14 dari 20 ditolak. Tanpa menyadari ini, mudah menyimpulkan
"rate limit tidak bekerja" padahal pengaturannya benar.

