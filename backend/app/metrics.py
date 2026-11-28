from prometheus_client import Counter, Histogram

CHAT_REQUESTS = Counter(
    "rag_chat_requests_total",
    "Jumlah permintaan /api/chat menurut mode jawaban.",
    ["mode"],
)

CHAT_DURATION = Histogram(
    "rag_chat_duration_seconds",
    "Durasi pemrosesan /api/chat.",
    buckets=(0.05, 0.1, 0.25, 0.5, 1, 2.5, 5, 10, 20, 30, 60),
)

LLM_REQUESTS = Counter(
    "rag_llm_requests_total",
    "Panggilan ke DeepSeek menurut hasilnya.",
    ["outcome"],
)

LLM_DURATION = Histogram(
    "rag_llm_duration_seconds",
    "Durasi panggilan DeepSeek.",
    buckets=(0.5, 1, 2.5, 5, 10, 20, 30, 60, 120),
)

INGEST_ROWS = Counter(
    "rag_ingest_rows_total",
    "Jumlah baris CSV yang berhasil di-ingest.",
)
