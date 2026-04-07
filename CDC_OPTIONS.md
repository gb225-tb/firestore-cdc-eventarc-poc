# CDC Options: Firestore (MongoDB-Compatible) → Pub/Sub

A comprehensive evaluation of all possible approaches to enable Change Data Capture (CDC)
between Firestore with MongoDB-compatible API and Google Cloud Pub/Sub, rated for fault
tolerance, scalability, latency, complexity, and cost.

**Project:** `sand-480914`
**Database:** Firestore with MongoDB compatibility (Enterprise edition)
**Goal:** Capture document changes (CREATE, UPDATE, DELETE) and publish structured
CDC events to Pub/Sub in a fault-tolerant, scalable manner.

---

## Table of Contents

1. [Overview of All Options](#1-overview-of-all-options)
2. [Option 1: Eventarc + Cloud Run Functions (Recommended)](#2-option-1-eventarc--cloud-run-functions-recommended)
3. [Option 2: Eventarc + Cloud Run Service](#3-option-2-eventarc--cloud-run-service)
4. [Option 3: Eventarc + Cloud Workflows](#4-option-3-eventarc--cloud-workflows)
5. [Option 4: Client-Side Listener (onSnapshot)](#5-option-4-client-side-listener-onsnapshot)
6. [Option 5: Datastream + Dataflow](#6-option-5-datastream--dataflow)
7. [Non-Viable Options](#7-non-viable-options)
8. [Head-to-Head Comparison](#8-head-to-head-comparison)
9. [Decision Matrix: When to Choose What](#9-decision-matrix-when-to-choose-what)
10. [Recommendation](#10-recommendation)
11. [Production Hardening for the Recommended Option](#11-production-hardening-for-the-recommended-option)

---

## 1. Overview of All Options

```
                           ┌──────────────────────────────────────────────────┐
                           │           CDC Options from Firestore            │
                           └──────────────────────┬───────────────────────────┘
                                                  │
             ┌────────────────┬───────────────┬────┴─────────┬────────────────┐
             │                │               │              │                │
             ▼                ▼               ▼              ▼                ▼
     ┌──────────────┐ ┌──────────────┐ ┌───────────┐ ┌───────────┐ ┌─────────────────┐
     │  Option 1    │ │  Option 2    │ │ Option 3  │ │ Option 4  │ │   Option 5      │
     │  Eventarc +  │ │  Eventarc +  │ │ Eventarc +│ │ onSnapshot│ │   Datastream +  │
     │  Cloud Run   │ │  Cloud Run   │ │ Workflows │ │ Listener  │ │   Dataflow      │
     │  Functions   │ │  Service     │ │           │ │           │ │                 │
     │  (2nd gen)   │ │  (container) │ │ (no code) │ │ (client)  │ │   (batch/stream)│
     └──────┬───────┘ └──────┬───────┘ └─────┬─────┘ └─────┬─────┘ └────────┬────────┘
            │                │               │              │                │
            ▼                ▼               ▼              ▼                ▼
     ┌─────────────────────────────────────────────────────────────────────────────┐
     │                              Pub/Sub Topic                                 │
     └─────────────────────────────────────────────────────────────────────────────┘
```

| # | Option | Fault Tolerant? | Scalable? | Best For |
|---|---|---|---|---|
| 1 | Eventarc + Cloud Run Functions | Yes | Yes | Most use cases (recommended) |
| 2 | Eventarc + Cloud Run Service | Yes | Very | High-throughput production (> 100 events/sec) |
| 3 | Eventarc + Cloud Workflows | Yes | Medium | Simple forwarding, no transformation |
| 4 | Client-side onSnapshot listener | No | No | Not recommended for production |
| 5 | Datastream + Dataflow | Yes | Very | Large-scale with exactly-once guarantees |

---

## 2. Option 1: Eventarc + Cloud Run Functions (Recommended)

**This is what the current POC implements.**

### Architecture

```
Firestore (MongoDB-compatible)
    │
    │  Document write via mongosh / PyMongo / Firestore SDK
    │
    ▼
Firestore Internal Change Detection
    │
    │  Mutation record (old + new document state)
    │
    ▼
Eventarc (location: nam5)
    │
    │  CloudEvent (protobuf DocumentEventData)
    │  type: google.cloud.firestore.document.v1.written
    │
    │  Delivery: Pub/Sub push → HTTPS POST
    │  Retry: exponential backoff, up to 7 days
    │
    ▼
Cloud Run Function (region: us-central1)
    │
    │  1. Parse protobuf payload
    │  2. Flatten Firestore field values → JSON
    │  3. Determine change type (CREATE/UPDATE/DELETE)
    │  4. Compute changed fields (for UPDATEs)
    │
    ▼
Pub/Sub Topic (firestore-cdc-events)
    │
    │  JSON CDC message + filterable attributes
    │
    ▼
Pub/Sub Subscription(s) → downstream consumers
```

### Fault Tolerance

| Failure Scenario | Behavior | Data Loss? |
|---|---|---|
| Cloud Run Function crashes | Eventarc retries with exponential backoff (up to 7 days) | No |
| Pub/Sub publish fails | Function raises exception → Eventarc retries the event | No |
| Eventarc service is down | Events queue in Firestore's internal event bus → delivered on recovery | No (short outage) |
| Function deployment during traffic | Eventarc queues events → delivered to new revision | No |
| Region outage (us-central1) | Events queue until region recovers | No |

### Scalability

| Parameter | Value | Adjustable? |
|---|---|---|
| Max instances per function | 10 (default) | Yes — up to 1000 |
| Min instances | 0 | Yes — set > 0 to avoid cold starts |
| Concurrency per instance | 1 | Fixed for event-driven functions |
| Effective throughput | ~10 concurrent events/function | Scale via max-instances |
| Eventarc delivery rate | ~1000 events/sec per trigger | Managed by Google |
| Pub/Sub publish rate | ~10,000 messages/sec per topic | Managed by Google |

### Evaluation

| Criteria | Rating | Notes |
|---|---|---|
| **Fault tolerance** | ★★★★☆ | At-least-once delivery. No exactly-once. |
| **Scalability** | ★★★★☆ | Auto-scales to hundreds of instances. |
| **Latency** | ★★★★☆ | 1–10 seconds end-to-end. |
| **Complexity** | ★★★★★ | ~130 lines of Python. One deploy command. |
| **Cost** | ★★★★★ | Free tier covers 2M invocations/month. |
| **Data transformation** | ★★★★★ | Full Python — parse, flatten, enrich, filter. |
| **MongoDB-compat support** | ★★★★★ | Fully supported (GA). |
| **Production readiness** | ★★★★☆ | GA. Add dead letter topic + idempotency for production. |

---

## 3. Option 2: Eventarc + Cloud Run Service

### Architecture

```
Firestore ──▶ Eventarc ──▶ Cloud Run Service (container) ──▶ Pub/Sub
                              │
                              │  FastAPI / Flask app
                              │  Receives CloudEvent via HTTP POST
                              │  Handles multiple concurrent requests
                              │  per instance (concurrency up to 1000)
```

### How It Differs from Option 1

Instead of a Cloud Function (managed source code deployment), you build and
deploy a **containerized HTTP service** that receives CloudEvents.

```python
# Example: FastAPI Cloud Run service receiving Firestore CloudEvents
from fastapi import FastAPI, Request
from cloudevents.http import from_http

app = FastAPI()

@app.post("/")
async def handle_event(request: Request):
    headers = dict(request.headers)
    body = await request.body()
    event = from_http(headers, body)
    # Process event and publish to Pub/Sub
    ...
```

### Fault Tolerance

Identical to Option 1 — Eventarc manages retries and delivery.

### Scalability

| Parameter | Cloud Run Function (Option 1) | Cloud Run Service (Option 2) |
|---|---|---|
| Concurrency per instance | 1 | Up to 1000 |
| Max instances | 1000 | 1000 |
| Effective throughput | 1000 events/sec | 1,000,000 events/sec (theoretical) |
| Memory sharing | Per-event | Shared across concurrent requests |
| Cold start | Per instance | Per instance (can be heavier) |

### Evaluation

| Criteria | Rating | Notes |
|---|---|---|
| **Fault tolerance** | ★★★★☆ | Same as Option 1 — Eventarc manages delivery. |
| **Scalability** | ★★★★★ | Concurrency per instance is the key advantage. |
| **Latency** | ★★★★★ | 1–5 seconds. Faster with min-instances > 0. |
| **Complexity** | ★★★☆☆ | Must build container, HTTP server, health checks, Dockerfile. |
| **Cost** | ★★★★☆ | Slightly higher due to container overhead. Min-instances adds cost. |
| **Data transformation** | ★★★★★ | Full flexibility — any language, any framework. |
| **Production readiness** | ★★★★★ | Full control over runtime, dependencies, scaling. |

### When to Choose Over Option 1

- Sustained throughput > 100 events/second
- Need concurrency > 1 per instance
- Want a custom HTTP server with health checks, metrics endpoints
- Already have a containerized deployment pipeline

---

## 4. Option 3: Eventarc + Cloud Workflows

### Architecture

```
Firestore ──▶ Eventarc ──▶ Cloud Workflows ──▶ Pub/Sub
                              │
                              │  YAML workflow definition
                              │  No code — just API calls
                              │  Calls Pub/Sub REST API directly
```

### Workflow Definition Example

```yaml
main:
  params: [event]
  steps:
    - extract_data:
        assign:
          - project_id: "sand-480914"
          - topic: "firestore-cdc-events"
          - event_data: ${event.data}
          - subject: ${event.subject}
    - publish_to_pubsub:
        call: googleapis.pubsub.v1.projects.topics.publish
        args:
          topic: ${"projects/" + project_id + "/topics/" + topic}
          body:
            messages:
              - data: ${base64.encode(json.encode_to_string(event_data))}
                attributes:
                  subject: ${subject}
```

### Fault Tolerance

| Aspect | Behavior |
|---|---|
| Workflow step fails | Built-in retry with configurable policy |
| Pub/Sub API call fails | Workflow retries the step |
| Eventarc delivery fails | Same retry as other options |

### Evaluation

| Criteria | Rating | Notes |
|---|---|---|
| **Fault tolerance** | ★★★★☆ | Workflows has built-in retry and error handling. |
| **Scalability** | ★★★☆☆ | Default concurrency limit ~100 concurrent executions. |
| **Latency** | ★★★☆☆ | 5–30 seconds. Workflow step execution adds overhead. |
| **Complexity** | ★★★★★ | Zero code — YAML only. Simplest option. |
| **Cost** | ★★★★★ | $0.01 per 1,000 steps. Cheapest option. |
| **Data transformation** | ★★☆☆☆ | Limited to Workflow expression language. Cannot parse protobuf. Raw event forwarding only. |
| **Production readiness** | ★★★☆☆ | Limited transformation capabilities reduce usefulness. |

### Key Limitation

**Cannot parse Firestore protobuf payloads.** The CloudEvent `data` field is
binary protobuf, and Workflows' expression language cannot deserialize it.
You would forward the raw event to Pub/Sub, requiring downstream consumers
to parse the protobuf themselves.

### When to Choose

- You want zero code and don't need data transformation
- Downstream consumers can handle raw protobuf
- Volume is low (< 100 events/sec)

---

## 5. Option 4: Client-Side Listener (onSnapshot)

### Architecture

```
Always-on process (GCE / GKE / Cloud Run with min-instances=1)
    │
    │  Firestore SDK: db.collection("products").onSnapshot(callback)
    │  Holds a persistent gRPC connection to Firestore
    │
    │  On each change → callback fires → publish to Pub/Sub
    │
    ▼
Pub/Sub Topic
```

### Fault Tolerance

| Failure Scenario | Behavior | Data Loss? |
|---|---|---|
| Process crashes | Events during downtime are MISSED — no replay | **YES** |
| Network disconnection | SDK reconnects, but changes during gap may be lost | **Possible** |
| Process restart | Must implement custom state tracking / checkpointing | Complex |
| Instance preemption (GCE) | Events lost unless checkpoint is durable | **YES** |

### Evaluation

| Criteria | Rating | Notes |
|---|---|---|
| **Fault tolerance** | ★★☆☆☆ | Single point of failure. No built-in retry or replay. |
| **Scalability** | ★★☆☆☆ | One listener per collection. Cannot horizontally scale without dedup. |
| **Latency** | ★★★★★ | Sub-second. Fastest option — real-time gRPC stream. |
| **Complexity** | ★★☆☆☆ | Must handle reconnection, state tracking, health monitoring, dedup. |
| **Cost** | ★★★☆☆ | Always-on compute. Plus Firestore read charges per snapshot. |
| **Data transformation** | ★★★★★ | Full code flexibility. |
| **MongoDB-compat support** | ★★☆☆☆ | Must use Firestore SDK for onSnapshot. MongoDB `watch()` not supported. |

### Critical Problem

```
Process crashes at 10:00:05
Process restarts at 10:00:15
                                  ← Events from 10:00:05 to 10:00:15 are LOST
                                  ← No way to replay from Firestore
```

**Not recommended for production CDC.** Use only for prototyping where
occasional data loss is acceptable.

---

## 6. Option 5: Datastream + Dataflow

### Architecture

```
Firestore ──▶ Datastream ──▶ Cloud Storage ──▶ Dataflow ──▶ Pub/Sub
               (CDC capture)    (staging area)   (transform)    (publish)
               (serverless)     (GCS bucket)     (Apache Beam)
```

### How It Works

1. **Datastream** connects to Firestore and captures all document changes
   (create, update, delete) as CDC records
2. Changes are written to **Cloud Storage** as Avro or JSON files
3. **Dataflow** (Apache Beam pipeline) reads from Cloud Storage, transforms
   the data, and publishes to Pub/Sub
4. Dataflow provides **exactly-once processing** guarantees

### Fault Tolerance

| Aspect | Behavior |
|---|---|
| Datastream failure | Resumes from last checkpoint. No data loss. |
| Dataflow worker failure | Dataflow redistributes work to other workers. |
| GCS unavailable | Datastream buffers and retries. |
| End-to-end guarantee | **Exactly-once** processing in Dataflow. |

### Evaluation

| Criteria | Rating | Notes |
|---|---|---|
| **Fault tolerance** | ★★★★★ | Exactly-once delivery. Full checkpointing. Most resilient option. |
| **Scalability** | ★★★★★ | Dataflow auto-scales workers. Handles millions of events/sec. |
| **Latency** | ★★☆☆☆ | 30 seconds to 5+ minutes. Involves GCS staging. Not real-time. |
| **Complexity** | ★★☆☆☆ | Multiple services. Dataflow pipeline in Java/Python. Complex configuration. |
| **Cost** | ★★☆☆☆ | Datastream + Dataflow workers + GCS = $50+/month even for low volume. |
| **Data transformation** | ★★★★★ | Full Apache Beam pipeline — windowing, aggregation, joins. |
| **Status** | ★★★☆☆ | Firestore MongoDB-compat support is in **Preview** (Pre-GA). |

### When to Choose

- Need **exactly-once** delivery guarantee (financial, compliance)
- Processing millions of events per day
- Need complex transformations (windowing, aggregation, joins)
- Latency of 30s–5min is acceptable
- Budget supports Dataflow worker costs

---

## 7. Non-Viable Options

These approaches **cannot** be used for CDC from Firestore MongoDB-compatible to Pub/Sub:

### MongoDB Change Streams (`watch`)

```javascript
// This does NOT work in Firestore MongoDB-compatible
db.collection("products").watch()  // → MongoServerError: not supported
```

**Why:** Firestore does not have a MongoDB oplog. The `watch` command and
`$changeStream` aggregation stage are explicitly unsupported.

### Cloud Audit Logs + Eventarc

```
Firestore write → Cloud Audit Log entry → Eventarc → Function
```

**Why not:** Audit logs capture API-level metadata (who called what endpoint)
but do **not** include document field data (old/new values). You get:

```json
{"method": "google.firestore.v1.Firestore.Commit", "resource": "projects/..."}
```

But NOT the document contents. Useless for CDC.

### Firestore Scheduled Export

```
Firestore → Scheduled Export → Cloud Storage → process diffs
```

**Why not:** Exports are full snapshots, not incremental changes. You'd need to
diff consecutive exports to find changes — extremely expensive, slow (hours), and
no individual change events. Not real-time CDC.

---

## 8. Head-to-Head Comparison

### Fault Tolerance Comparison

```
                            Fault Tolerance
                     Low ◄──────────────────► High

Option 4 (onSnapshot)   ██░░░░░░░░  2/5  ← Single point of failure
Option 3 (Workflows)    ████████░░  4/5  ← Built-in retry
Option 1 (Functions)    ████████░░  4/5  ← Eventarc retry up to 7 days
Option 2 (Cloud Run)    ████████░░  4/5  ← Same as Option 1
Option 5 (Datastream)   ██████████  5/5  ← Exactly-once, full checkpointing
```

### Scalability Comparison

```
                             Scalability
                     Low ◄──────────────────► High

Option 4 (onSnapshot)   ██░░░░░░░░  2/5  ← Single listener, no horizontal scale
Option 3 (Workflows)    ██████░░░░  3/5  ← ~100 concurrent execution limit
Option 1 (Functions)    ████████░░  4/5  ← Auto-scale to 1000 instances
Option 2 (Cloud Run)    ██████████  5/5  ← 1000 instances × 1000 concurrency
Option 5 (Datastream)   ██████████  5/5  ← Dataflow auto-scales workers
```

### Latency Comparison

```
                              Latency
                  Slower ◄──────────────────► Faster

Option 5 (Datastream)   ██░░░░░░░░  30s–5min
Option 3 (Workflows)    ████░░░░░░  5–30s
Option 1 (Functions)    ██████░░░░  1–10s
Option 2 (Cloud Run)    ████████░░  1–5s
Option 4 (onSnapshot)   ██████████  < 1s
```

### Cost Comparison (POC volume: < 1000 events/day)

```
                               Cost
                    High ◄──────────────────► Low

Option 5 (Datastream)   ██░░░░░░░░  $50+/month
Option 4 (onSnapshot)   ████░░░░░░  $15+/month (always-on compute)
Option 2 (Cloud Run)    ██████░░░░  $0–5/month
Option 1 (Functions)    ██████████  ~$0/month (free tier)
Option 3 (Workflows)    ██████████  ~$0/month (cheapest)
```

### Full Comparison Table

| Criteria | Option 1: Functions | Option 2: Cloud Run | Option 3: Workflows | Option 4: onSnapshot | Option 5: Datastream |
|---|---|---|---|---|---|
| **Fault tolerance** | High | High | High | **Low** | Very High |
| **Scalability** | High | Very High | Medium | **Low** | Very High |
| **Latency** | 1–10s | 1–5s | 5–30s | < 1s | 30s–5min |
| **Complexity** | Low | Medium | Very Low | High | High |
| **Cost (POC)** | ~$0 | ~$0–5 | ~$0 | $15+ | $50+ |
| **Cost (Production)** | Low | Low–Med | Very Low | Med–High | High |
| **Data transformation** | Full | Full | **Limited** | Full | Full |
| **Ordering** | No | No | No | Per-doc | **Yes** |
| **Delivery guarantee** | At-least-once | At-least-once | At-least-once | **None** | **Exactly-once** |
| **MongoDB-compat** | GA | GA | GA | **Partial** | Preview |
| **Code required** | ~130 lines Python | Container + app | YAML only | Full app | Beam pipeline |
| **Managed infra** | Fully | Fully | Fully | **Self-managed** | Fully |
| **GA status** | GA | GA | GA | N/A | **Preview** |

---

## 9. Decision Matrix: When to Choose What

### Choose Option 1 (Eventarc + Cloud Run Functions) when:

- ✅ Building a POC or MVP
- ✅ Event volume < 100/sec
- ✅ Need data transformation (flatten protobuf, compute changed fields)
- ✅ Want minimal code and infrastructure
- ✅ At-least-once delivery is acceptable
- ✅ Cost must be minimal

### Choose Option 2 (Eventarc + Cloud Run Service) when:

- ✅ Sustained event volume > 100/sec
- ✅ Need concurrency > 1 per instance
- ✅ Already have a containerized deployment pipeline
- ✅ Want custom HTTP endpoints (health, metrics, readiness)
- ✅ Need to process events from multiple sources in one service

### Choose Option 3 (Eventarc + Workflows) when:

- ✅ Zero code is a hard requirement
- ✅ No data transformation needed (raw forwarding)
- ✅ Event volume < 100/sec
- ✅ Downstream consumers can parse Firestore protobuf

### Choose Option 4 (onSnapshot) when:

- ⚠️ Sub-second latency is non-negotiable
- ⚠️ Occasional data loss is acceptable
- ⚠️ You have infrastructure for always-on processes
- ❌ Not recommended for production CDC

### Choose Option 5 (Datastream + Dataflow) when:

- ✅ Need exactly-once delivery guarantee
- ✅ Processing millions of events per day
- ✅ Need complex transformations (windowing, joins, aggregation)
- ✅ Latency of 30s–5min is acceptable
- ✅ Budget supports Dataflow worker costs
- ⚠️ Willing to use Pre-GA features

---

## 10. Recommendation

### Best Overall: Option 1 — Eventarc + Cloud Run Functions (2nd Gen)

```
┌─────────────────────────────────────────────────────────────────┐
│                                                                 │
│   RECOMMENDED: Eventarc + Cloud Run Functions (2nd Gen)         │
│                                                                 │
│   ✓ Fault tolerant (Eventarc retry up to 7 days)                │
│   ✓ Scalable (auto-scale 0 → 1000 instances)                   │
│   ✓ Low latency (1–10 seconds)                                  │
│   ✓ Minimal code (~130 lines Python)                            │
│   ✓ Near-zero cost (free tier covers POC + most prod)           │
│   ✓ Full data transformation (protobuf → clean JSON)            │
│   ✓ GA support for MongoDB-compatible Firestore                 │
│   ✓ Google's officially recommended pattern                     │
│                                                                 │
│   Implemented in this POC:                                      │
│     Native:   ./scripts/setup.sh                                │
│     MongoDB:  ./scripts/setup-mongodb-compat.sh                 │
│                                                                 │
└─────────────────────────────────────────────────────────────────┘
```

**Why it wins:**

1. **Best fault tolerance / complexity ratio** — Eventarc's managed retry
   (exponential backoff, 7-day retention) provides enterprise-grade reliability
   with zero infrastructure management.

2. **Best scalability / cost ratio** — Auto-scales from 0 to 1000 instances
   at near-zero cost. Free tier covers 2M invocations/month.

3. **Full data transformation** — The Python function parses Firestore protobuf,
   flattens field values to clean JSON, computes changed fields, and publishes
   structured CDC messages with filterable Pub/Sub attributes.

4. **Simplest path from POC to production** — Same architecture scales from
   10 events/day (POC) to 100,000 events/day (production) by adjusting
   `--max-instances`.

---

## 11. Production Hardening for the Recommended Option

The current POC can be production-hardened without changing the architecture:

### 1. Dead Letter Topic

Capture events that fail after maximum retries:

```bash
# Create dead letter topic
gcloud pubsub topics create firestore-cdc-dead-letter

# Update subscription with dead letter policy
gcloud pubsub subscriptions update firestore-cdc-events-sub \
  --dead-letter-topic=firestore-cdc-dead-letter \
  --max-delivery-attempts=10
```

### 2. Idempotent Consumers

Each CDC message includes a unique `event_id`. Downstream consumers should
deduplicate on this field to handle at-least-once delivery:

```python
# Consumer pseudocode
processed_ids = redis_client.smembers("processed_events")
if message.event_id not in processed_ids:
    process(message)
    redis_client.sadd("processed_events", message.event_id)
```

### 3. Pub/Sub Ordering Keys

Enable ordered delivery per document:

```python
# In the Cloud Function — publish with ordering key
future = publisher.publish(
    topic_path,
    data=message_bytes,
    ordering_key=doc_path,  # e.g., "products/prod-001"
    **attributes,
)
```

### 4. Higher Throughput

```bash
gcloud functions deploy cdc-products-handler \
  --gen2 --region=us-central1 \
  --max-instances=100 \
  --memory=512Mi \
  --timeout=120s \
  --quiet
```

### 5. Reduce Cold Starts

```bash
gcloud functions deploy cdc-products-handler \
  --gen2 --region=us-central1 \
  --min-instances=1 \
  --quiet
```

### 6. Monitoring & Alerting

See [DEVOPS_GUIDE.md](DEVOPS_GUIDE.md) for:
- Cloud Monitoring alert policies
- Logs Explorer queries
- Pub/Sub backlog monitoring
- Incident response runbook

---

## Related Documentation

| Document | Description |
|---|---|
| [README.md](README.md) | Main project overview and architecture |
| [MONGODB_COMPAT_README.md](MONGODB_COMPAT_README.md) | MongoDB-compatible Firestore: change streams vs Eventarc |
| [IAM_PERMISSIONS.md](IAM_PERMISSIONS.md) | Service accounts and IAM roles |
| [DEVOPS_GUIDE.md](DEVOPS_GUIDE.md) | DevOps runbook: deploy, monitor, scale, troubleshoot |
