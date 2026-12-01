"""Model calls through Cortex AI Gateway, keyed to the run.

Every call carries the run's trace context and conversation ID, so the
gateway's span joins the run: trace_id = RUN_ID (32 hex digits) and
gen_ai.conversation.id = RUN_ID (section 6).
"""
from __future__ import annotations

import os
import pathlib
import secrets

import anthropic


def gateway_url(base: str) -> str:
    # The account host can contain "_", which fails TLS; only the host changes
    scheme, rest = base.split("://", 1)
    host, path = rest.split("/", 1)
    return f"{scheme}://{host.replace('_', '-')}/{path}"


def run_headers(run_id: str, parent_span_id: str | None = None) -> dict[str, str]:
    span = parent_span_id or secrets.token_hex(8)
    return {"traceparent": f"00-{run_id}-{span}-01", "x-snowflake-ai-gateway-conversation-id": run_id}


class GatewayModel:
    """Anthropic Messages API on the gateway, one instance per run."""

    def __init__(self, run_id: str, base_url: str | None = None, pat: str | None = None):
        self.run_id = run_id
        self.base = gateway_url(base_url or os.environ["GATEWAY_URL"])
        token = pat or pathlib.Path(os.environ.get("PAT_FILE", "keys/trace_lab.pat")).read_text().strip()
        self.client = anthropic.Anthropic(base_url=self.base, auth_token=token, max_retries=2, timeout=180)

    def complete(self, model: str, system: str, prompt: str, max_tokens: int) -> str:
        msg = self.client.messages.create(
            model=model, max_tokens=max_tokens, system=system,
            messages=[{"role": "user", "content": prompt}],
            extra_headers=run_headers(self.run_id),
        )
        return "".join(b.text for b in msg.content if b.type == "text")
