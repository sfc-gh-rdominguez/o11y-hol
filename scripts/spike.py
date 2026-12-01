# /// script
# requires-python = ">=3.11"
# dependencies = ["requests", "opentelemetry-sdk", "opentelemetry-exporter-otlp-proto-http"]
# ///
"""Phase 2 spike: one client OTel span and, inside it, one model call, both
through AI Gateway and both keyed to a fresh RUN_ID. Prints the RUN_ID.

The W3C trace ID is the RUN_ID itself (32 hex digits), and the model call sends
it as `traceparent` and as the conversation ID, so the gateway's span and the
client's span share a trace and carry the RUN_ID.

Usage: GATEWAY_URL=<base_url> uv run scripts/spike.py
"""
import os
import pathlib
import sys
import uuid

import requests
from opentelemetry import trace
from opentelemetry.exporter.otlp.proto.http.trace_exporter import OTLPSpanExporter
from opentelemetry.sdk.resources import Resource
from opentelemetry.sdk.trace import TracerProvider
from opentelemetry.sdk.trace.export import SimpleSpanProcessor
from opentelemetry.trace import NonRecordingSpan, SpanContext, TraceFlags

MODEL = os.environ.get("SPIKE_MODEL", "claude-haiku-5-5")


def gateway_url(base: str) -> str:
    # The account host can contain "_", which fails TLS; only the host changes
    scheme, rest = base.split("://", 1)
    host, path = rest.split("/", 1)
    return f"{scheme}://{host.replace('_', '-')}/{path}"


def main() -> None:
    base = gateway_url(os.environ["GATEWAY_URL"])
    pat = pathlib.Path(os.environ.get("PAT_FILE", "keys/trace_lab.pat")).read_text().strip()
    run_id = uuid.uuid4().hex

    provider = TracerProvider(resource=Resource.create({"service.name": "trace-lab-spike"}))
    provider.add_span_processor(SimpleSpanProcessor(OTLPSpanExporter(
        endpoint=f"{base}/telemetry/v1/traces", headers={"Authorization": f"Bearer {pat}"})))
    tracer = provider.get_tracer("trace-lab")

    # Start the trace at RUN_ID rather than a random ID
    root = SpanContext(trace_id=int(run_id, 16), span_id=int(uuid.uuid4().hex[:16], 16),
                       is_remote=True, trace_flags=TraceFlags(TraceFlags.SAMPLED))
    with tracer.start_as_current_span("refund.spike", context=trace.set_span_in_context(NonRecordingSpan(root)),
                                      attributes={"gen_ai.conversation.id": run_id, "lab.run_id": run_id}) as span:
        traceparent = f"00-{run_id}-{span.get_span_context().span_id:016x}-01"
        r = requests.post(f"{base}/v1/messages", timeout=180, headers={
            "Authorization": f"Bearer {pat}",
            "anthropic-version": "2023-06-01",
            "traceparent": traceparent,
            "x-snowflake-ai-gateway-conversation-id": run_id,
        }, json={"model": MODEL, "max_tokens": 32,
                 "messages": [{"role": "user", "content": "Reply with the single word: ready"}]})
        span.set_attribute("http.status_code", r.status_code)
        print(f"model call: HTTP {r.status_code} {MODEL}", file=sys.stderr)
        if not r.ok:
            print(r.text[:500], file=sys.stderr)
            sys.exit(1)
        print(f"reply: {r.json()['content'][0]['text']!r}", file=sys.stderr)

    provider.shutdown()  # flushes the client span; raises nothing, so check below
    print(run_id)


if __name__ == "__main__":
    main()
