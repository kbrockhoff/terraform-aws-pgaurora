"""Firehose record transform for the DMS change stream.

DMS writes {"data": {...}, "before_image": {...}, "metadata": {...}} to Kinesis. The raw table needs a
top-level timestamp to partition on, so each record becomes one row with:
  captured_at   metadata.timestamp, normalized to ISO-8601 UTC
  metadata      as DMS wrote it
  data          the row after the change, as JSON text
  before_image  the row before an update or delete, as JSON text
Row images stay JSON text so source schema changes never change the table (FR-017).
"""

import base64
import json
from datetime import datetime, timezone


def _captured_at(value, arrival_ms):
    if value:
        text = value.strip().replace(" ", "T")
        if text.endswith("Z"):
            text = text[:-1] + "+00:00"
        parsed = datetime.fromisoformat(text)
        if parsed.tzinfo is None:
            parsed = parsed.replace(tzinfo=timezone.utc)
    else:
        # Control records without a timestamp: fall back to the time the stream received them
        parsed = datetime.fromtimestamp(arrival_ms / 1000, tz=timezone.utc)
    return parsed.astimezone(timezone.utc).isoformat(timespec="microseconds").replace("+00:00", "Z")


def _json_text(value):
    return None if value is None else json.dumps(value, separators=(",", ":"), ensure_ascii=False)


def transform(payload, arrival_ms):
    record = json.loads(payload)
    metadata = record.get("metadata") or {}
    row = {
        "captured_at": _captured_at(metadata.get("timestamp"), arrival_ms),
        "metadata": metadata,
        "data": _json_text(record.get("data")),
        "before_image": _json_text(record.get("before_image")),
    }
    return json.dumps(row, separators=(",", ":"), ensure_ascii=False) + "\n"


def handler(event, context):
    output = []
    for item in event["records"]:
        try:
            row = transform(base64.b64decode(item["data"]), item.get("approximateArrivalTimestamp", 0))
            output.append({
                "recordId": item["recordId"],
                "result": "Ok",
                "data": base64.b64encode(row.encode("utf-8")).decode("ascii"),
            })
        except (ValueError, TypeError, AttributeError) as err:
            # Firehose sends the original record to the dead-letter bucket under errors/
            print(f"record {item['recordId']} not transformed: {type(err).__name__}: {err}")
            output.append({"recordId": item["recordId"], "result": "ProcessingFailed", "data": item["data"]})
    return {"records": output}
