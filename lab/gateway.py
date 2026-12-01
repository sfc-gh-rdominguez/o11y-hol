"""Model calls through Cortex AI Gateway, keyed to the run.

The Anthropic SDK records a span for each call and sends that span's
traceparent, so the gateway's span shares the run's trace (trace_id = RUN_ID,
from telemetry.run_root). The conversation-ID header makes the gateway record
gen_ai.conversation.id = RUN_ID (section 6).
"""
from __future__ import annotations

import os
import pathlib

import anthropic


def gateway_url(base: str) -> str:
    # The account host can contain "_", which fails TLS; only the host changes
    scheme, rest = base.split("://", 1)
    host, path = rest.split("/", 1)
    return f"{scheme}://{host.replace('_', '-')}/{path}"


def read_pat() -> str:
    return pathlib.Path(os.environ.get("PAT_FILE", "keys/trace_lab.pat")).read_text().strip()


class GatewayModel:
    """Anthropic Messages API on the gateway, one instance per run."""

    def __init__(self, run_id: str, base_url: str | None = None, pat: str | None = None):
        self.run_id = run_id
        self.base = gateway_url(base_url or os.environ["GATEWAY_URL"])
        self.client = anthropic.Anthropic(
            base_url=self.base, auth_token=pat or read_pat(), max_retries=2, timeout=180,
            # The global tracer provider; metadata only, no prompt content
            open_telemetry={"traces": True, "conversation_id": run_id},
        )

    def complete(self, model: str, system: str, prompt: str, max_tokens: int) -> str:
        msg = self.client.messages.create(
            model=model, max_tokens=max_tokens, system=system,
            messages=[{"role": "user", "content": prompt}],
            extra_headers={"x-snowflake-ai-gateway-conversation-id": self.run_id},
        )
        return "".join(b.text for b in msg.content if b.type == "text")
