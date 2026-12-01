"""Client telemetry: both OTel sources export to the gateway (section 7.2).

1. LangGraph, through LangSmith's OTel exporter in OTel-only mode. Its trace ID
   is the root run's UUID, so invoking the graph with run_id=RUN_ID puts its
   spans on the RUN_ID trace.
2. The Anthropic SDK, which records one CLIENT span per call under the current
   OTel context and sends that span's traceparent with the request.

Both use the global tracer provider set here, whose exporter sends to
<gateway>/telemetry/v1/traces with the PAT.
"""
from __future__ import annotations

import contextlib
import os
import secrets

from opentelemetry import context, trace
from opentelemetry.exporter.otlp.proto.http.trace_exporter import OTLPSpanExporter
from opentelemetry.sdk.resources import Resource
from opentelemetry.sdk.trace import TracerProvider
from opentelemetry.sdk.trace.export import BatchSpanProcessor
from opentelemetry.trace import NonRecordingSpan, SpanContext, TraceFlags

SERVICE_NAME = "trace-lab-agents"


def setup(gateway_base: str, pat: str) -> TracerProvider:
    # LangSmith reads these when its client is first built, so set them first
    os.environ.update({
        "LANGSMITH_TRACING": "true",
        "LANGSMITH_OTEL_ENABLED": "true",
        "LANGSMITH_OTEL_ONLY": "true",
    })
    provider = TracerProvider(resource=Resource.create({"service.name": SERVICE_NAME}))
    provider.add_span_processor(BatchSpanProcessor(OTLPSpanExporter(
        endpoint=f"{gateway_base}/telemetry/v1/traces", headers={"Authorization": f"Bearer {pat}"})))
    trace.set_tracer_provider(provider)
    return provider


@contextlib.contextmanager
def run_root(run_id: str):
    """Make RUN_ID the trace ID of every span started inside."""
    root = SpanContext(trace_id=int(run_id, 16), span_id=int(secrets.token_hex(8), 16),
                       is_remote=True, trace_flags=TraceFlags(TraceFlags.SAMPLED))
    token = context.attach(trace.set_span_in_context(NonRecordingSpan(root)))
    try:
        yield
    finally:
        context.detach(token)


def flush(provider: TracerProvider) -> None:
    # LangSmith builds its spans when its tracer exports, so wait for it first
    from langchain_core.tracers.langchain import wait_for_all_tracers

    wait_for_all_tracers()
    provider.force_flush()
