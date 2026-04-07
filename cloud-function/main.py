import functions_framework
import json
import logging
import os

from cloudevents.http import CloudEvent
from google.cloud import pubsub_v1
from google.events.cloud.firestore_v1 import DocumentEventData
from google.protobuf.json_format import MessageToDict

logging.basicConfig(level=logging.INFO)
logger = logging.getLogger(__name__)

PROJECT_ID = os.environ.get("GCP_PROJECT", os.environ.get("GOOGLE_CLOUD_PROJECT"))
PUBSUB_TOPIC = os.environ.get("PUBSUB_TOPIC", "firestore-cdc-events")

publisher = pubsub_v1.PublisherClient()


def _convert_value(value: dict):
    """Convert a single Firestore Value proto to a native Python type."""
    for type_key in (
        "stringValue", "integerValue", "doubleValue",
        "booleanValue", "timestampValue", "referenceValue", "bytesValue",
    ):
        if type_key in value:
            v = value[type_key]
            return int(v) if type_key == "integerValue" else v

    if "nullValue" in value:
        return None
    if "arrayValue" in value:
        return [_convert_value(v) for v in value["arrayValue"].get("values", [])]
    if "mapValue" in value:
        return _flatten_fields(value["mapValue"].get("fields", {}))
    if "geoPointValue" in value:
        gp = value["geoPointValue"]
        return {"latitude": gp.get("latitude", 0), "longitude": gp.get("longitude", 0)}
    return value


def _flatten_fields(fields: dict) -> dict:
    """Convert Firestore fields map {key: {typeValue: val}} to {key: val}."""
    return {k: _convert_value(v) for k, v in fields.items()}


def _extract_document_data(doc_dict: dict | None) -> dict | None:
    if not doc_dict:
        return None
    return _flatten_fields(doc_dict.get("fields", {}))


def _determine_change_type(old_doc: dict | None, new_doc: dict | None) -> str:
    has_old = old_doc is not None
    has_new = new_doc is not None
    if has_new and not has_old:
        return "CREATE"
    if has_new and has_old:
        return "UPDATE"
    if not has_new and has_old:
        return "DELETE"
    return "UNKNOWN"


def _get_changed_fields(old_data: dict | None, new_data: dict | None) -> list[str]:
    if not old_data or not new_data:
        return []
    all_keys = set(old_data.keys()) | set(new_data.keys())
    return sorted(k for k in all_keys if old_data.get(k) != new_data.get(k))


@functions_framework.cloud_event
def on_firestore_change(cloud_event: CloudEvent):
    """Receive a Firestore document change event and publish a CDC message to Pub/Sub."""
    firestore_payload = DocumentEventData()
    firestore_payload._pb.ParseFromString(cloud_event.data)

    old_doc = MessageToDict(firestore_payload.old_value._pb) or None
    new_doc = MessageToDict(firestore_payload.value._pb) or None

    if old_doc and not old_doc.get("name"):
        old_doc = None
    if new_doc and not new_doc.get("name"):
        new_doc = None

    change_type = _determine_change_type(old_doc, new_doc)

    subject = cloud_event.get("subject", "") or ""
    doc_path = subject.removeprefix("documents/")
    parts = doc_path.split("/")
    collection = parts[0] if parts else ""
    document_id = parts[-1] if len(parts) >= 2 else ""

    old_data = _extract_document_data(old_doc)
    new_data = _extract_document_data(new_doc)

    source = cloud_event["source"]
    database = source.split("/databases/")[-1] if "/databases/" in source else ""

    cdc_event = {
        "event_id": cloud_event["id"],
        "event_type": change_type,
        "event_time": cloud_event["time"],
        "source": source,
        "database": database,
        "document_path": doc_path,
        "collection": collection,
        "document_id": document_id,
        "old_data": old_data,
        "new_data": new_data,
    }

    if change_type == "UPDATE":
        cdc_event["changed_fields"] = _get_changed_fields(old_data, new_data)

    topic_path = publisher.topic_path(PROJECT_ID, PUBSUB_TOPIC)
    message_bytes = json.dumps(cdc_event, default=str).encode("utf-8")

    attributes = {
        "event_type": change_type,
        "collection": collection,
        "document_id": document_id,
    }

    future = publisher.publish(topic_path, data=message_bytes, **attributes)
    message_id = future.result()

    logger.info(
        "Published CDC event: type=%s path=%s pubsub_msg_id=%s",
        change_type, doc_path, message_id,
    )
