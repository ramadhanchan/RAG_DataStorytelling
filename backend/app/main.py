import time

from fastapi import FastAPI, Request
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import Response
from prometheus_client import CONTENT_TYPE_LATEST, generate_latest

from .api import router
from .config import settings
from .metrics import CHAT_DURATION

app = FastAPI(title="RAG Data Storytelling")
app.add_middleware(CORSMiddleware, allow_origins=["http://localhost:3000"], allow_credentials=True, allow_methods=["*"], allow_headers=["*"])
app.include_router(router, prefix="/api")


@app.middleware("http")
async def observe_chat(request: Request, call_next):
    if request.url.path != "/api/chat":
        return await call_next(request)
    started = time.perf_counter()
    response = await call_next(request)
    CHAT_DURATION.observe(time.perf_counter() - started)
    return response


@app.get("/health")
def health() -> dict[str, str]:
    return {"status": "ok"}


@app.get("/metrics")
def metrics():
    if not settings.metrics_enabled:
        return Response(status_code=404)
    return Response(generate_latest(), media_type=CONTENT_TYPE_LATEST)
