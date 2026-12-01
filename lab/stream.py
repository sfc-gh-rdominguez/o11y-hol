"""Snowpipe Streaming (high-performance architecture), as TRACE_LAB_SVC.

One client per table, each writing through the table's default
<TABLE>-STREAMING pipe, with one channel per process. The SDK takes a key
pair, not the PAT: keys/trace_lab_svc.p8 (just keypair, just set-key).
"""
from __future__ import annotations

import os
import pathlib
import threading
import uuid

from snowflake.ingest.streaming import StreamingIngestClient

DATABASE, SCHEMA = "REFUND_TRACE_LAB", "OUTCOMES"


def _properties() -> dict:
    account = os.environ["SNOWFLAKE_ACCOUNT"]
    key = pathlib.Path(os.environ.get("SVC_KEY_FILE", "keys/trace_lab_svc.p8")).read_text()
    # The account host can contain "_", which fails TLS
    host = f"{account.lower().replace('_', '-')}.snowflakecomputing.com"
    return {"account": account, "user": "TRACE_LAB_SVC", "role": "TRACE_LAB_APP_RL",
            "url": f"https://{host}:443", "private_key": key}


class Streams:
    """Append rows to any of the lab's streaming tables, from any thread."""

    def __init__(self, tables: list[str], name: str):
        props = _properties()
        self._lock = threading.Lock()
        self._clients, self._channels = {}, {}
        # A channel name per process, so concurrent writers never share one
        suffix = f"{name}_{os.getpid()}_{uuid.uuid4().hex[:6]}"
        for t in tables:
            client = StreamingIngestClient(client_name=f"{t}_{suffix}", db_name=DATABASE, schema_name=SCHEMA,
                                           pipe_name=f"{t}-STREAMING", properties=props)
            channel, _ = client.open_channel(channel_name=suffix)
            self._clients[t], self._channels[t] = client, channel
        # Offsets count each channel's own appends, so a commit wait can finish
        self._offsets = {t: 0 for t in tables}

    def append(self, table: str, rows: list[dict]) -> None:
        if not rows:
            return
        with self._lock:
            self._offsets[table] += 1
            tok = str(self._offsets[table])
            self._channels[table].append_rows(rows, tok, tok)

    def wait_committed(self, table: str, timeout_seconds: int = 120) -> None:
        """Block until everything appended to `table` so far is committed."""
        last = self._offsets[table]
        if last:
            self._channels[table].wait_for_commit(lambda tok: tok is not None and int(tok) >= last,
                                                  timeout_seconds=timeout_seconds)

    def status(self) -> dict[str, dict]:
        out = {}
        for t, ch in self._channels.items():
            s = ch.get_channel_status()
            out[t] = {"inserted": s.rows_inserted_count, "errors": s.rows_error_count,
                      "last_error": s.last_error_message}
        return out

    def close(self, timeout_seconds: int = 120) -> None:
        """Flush, wait until every channel's rows are committed, then close."""
        for t, ch in self._channels.items():
            last = self._offsets[t]
            if last:
                ch.wait_for_commit(lambda tok, last=last: tok is not None and int(tok) >= last,
                                   timeout_seconds=timeout_seconds)
            ch.close()
        for c in self._clients.values():
            c.close()
