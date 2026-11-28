import pytest
from fastapi.testclient import TestClient

from app import main
from app.config import settings

TEST_DB = "data/test_sales.db"
SAMPLE = b"judul_buku,penulis,bahasa,tahun,penjualan (juta),genre\nLaskar Pelangi,Andrea Hirata,Indonesia,2005,8.5,Sastra"


@pytest.fixture
def client(monkeypatch):
    monkeypatch.setattr(settings, "database_path", TEST_DB)
    monkeypatch.setattr(settings, "deepseek_api_key", "")
    monkeypatch.setattr(settings, "vector_enabled", False)
    return TestClient(main.app)


class TestMetricsEndpoint:
    def test_metrics_exposed(self, client):
        response = client.get("/metrics")
        assert response.status_code == 200
        assert "rag_chat_requests_total" in response.text

    def test_metrics_can_be_disabled(self, client, monkeypatch):
        monkeypatch.setattr(settings, "metrics_enabled", False)
        assert client.get("/metrics").status_code == 404

    def test_chat_increments_mode_counter(self, client):
        client.post("/api/upload/csv", files={"file": ("s.csv", SAMPLE, "text/csv")})
        client.post("/api/chat", json={"message": "Laskar Pelangi", "session_id": "metrics-1"})
        text = client.get("/metrics").text
        assert 'rag_chat_requests_total{mode="local-fallback"}' in text

    def test_llm_skipped_when_no_key(self, client):
        client.post("/api/upload/csv", files={"file": ("s.csv", SAMPLE, "text/csv")})
        client.post("/api/chat", json={"message": "Laskar Pelangi", "session_id": "metrics-2"})
        text = client.get("/metrics").text
        assert 'rag_llm_requests_total{outcome="skipped"}' in text

    def test_chat_duration_recorded(self, client):
        client.post("/api/upload/csv", files={"file": ("s.csv", SAMPLE, "text/csv")})
        client.post("/api/chat", json={"message": "Laskar Pelangi", "session_id": "metrics-3"})
        text = client.get("/metrics").text
        assert "rag_chat_duration_seconds_count" in text

    def test_ingest_rows_counter(self, client):
        client.post("/api/upload/csv", files={"file": ("s.csv", SAMPLE, "text/csv")})
        text = client.get("/metrics").text
        assert "rag_ingest_rows_total" in text
