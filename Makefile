.PHONY: help config build up down restart ps logs health backup restore clean

COMPOSE := docker compose

help:
	@echo "Target yang tersedia:"
	@echo "  make config   Validasi docker-compose.yml"
	@echo "  make build    Build ulang image"
	@echo "  make up       Jalankan stack (detached)"
	@echo "  make down     Hentikan stack"
	@echo "  make restart  Restart semua service"
	@echo "  make ps       Status + health tiap container"
	@echo "  make logs     Ikuti log semua service"
	@echo "  make health   Uji endpoint health dari host"
	@echo "  make backup   Backup SQLite + Chroma ke backups/"
	@echo "  make restore  Restore dari BACKUP=<file.tar.gz>"
	@echo "  make clean    Hentikan stack dan hapus volume cache model"

config:
	$(COMPOSE) config --quiet && echo "docker-compose.yml valid"

build:
	$(COMPOSE) build

up:
	$(COMPOSE) up -d
	@echo "Tunggu healthcheck..."
	@sleep 3
	@$(COMPOSE) ps

down:
	$(COMPOSE) down

restart:
	$(COMPOSE) restart
	@$(COMPOSE) ps

ps:
	$(COMPOSE) ps

logs:
	$(COMPOSE) logs -f --tail=100

health:
	@echo "--- frontend ---"
	@curl -fsS -o /dev/null -w "HTTP %{http_code}\n" http://localhost:3000/healthz || echo "GAGAL"
	@echo "--- backend lewat proxy nginx ---"
	@curl -fsS -o /dev/null -w "HTTP %{http_code}\n" http://localhost:3000/api/ingests || echo "GAGAL"
	@echo "--- backend /health langsung ---"
	@$(COMPOSE) exec -T backend python -c "import urllib.request;print(urllib.request.urlopen('http://127.0.0.1:8000/health').read().decode())"
	@echo "--- chroma ---"
	@$(COMPOSE) exec -T chroma bash -c 'exec 3<>/dev/tcp/127.0.0.1/8000 && printf "GET /api/v2/heartbeat HTTP/1.0\r\nHost: 127.0.0.1\r\n\r\n" >&3 && head -1 <&3'
	@echo "--- uid backend (harus bukan 0) ---"
	@$(COMPOSE) exec -T backend id

backup:
	@bash scripts/backup.sh

restore:
	@test -n "$(BACKUP)" || { echo "Pakai: make restore BACKUP=backups/xxx.tar.gz"; exit 1; }
	@bash scripts/restore.sh "$(BACKUP)"

clean:
	$(COMPOSE) down -v
