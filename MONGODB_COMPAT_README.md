# Firestore with MongoDB Compatibility — CDC Guide

A detailed guide covering Change Data Capture (CDC) for Firestore with
MongoDB-compatible API access, including how change detection works, what is
and isn't supported, and how it compares to native Firestore and native MongoDB.

---

## Table of Contents

1. [The Key Clarification: Change Streams vs Eventarc](#1-the-key-clarification-change-streams-vs-eventarc)
2. [How CDC Works in Each Database](#2-how-cdc-works-in-each-database)
3. [Why MongoDB Change Streams Are Not Supported](#3-why-mongodb-change-streams-are-not-supported)
4. [Eventarc: The Only CDC Mechanism for Firestore](#4-eventarc-the-only-cdc-mechanism-for-firestore)
5. [Do You Need to Enable Change Streams?](#5-do-you-need-to-enable-change-streams)
6. [Comparison: Native MongoDB vs Firestore MongoDB-Compatible vs Native Firestore](#6-comparison-native-mongodb-vs-firestore-mongodb-compatible-vs-native-firestore)
7. [MongoDB-Compatible Firestore Setup Details](#7-mongodb-compatible-firestore-setup-details)
8. [Connecting with MongoDB Tools](#8-connecting-with-mongodb-tools)
9. [Testing CDC Events via mongosh](#9-testing-cdc-events-via-mongosh)
10. [Limitations and Unsupported MongoDB Features](#10-limitations-and-unsupported-mongodb-features)
11. [Pricing: Standard vs Enterprise Edition](#11-pricing-standard-vs-enterprise-edition)
12. [FAQ](#12-faq)

---

## 1. The Key Clarification: Change Streams vs Eventarc

There is an important distinction that is often confused:

### MongoDB Change Streams (NOT available)

In **native MongoDB**, change streams allow applications to subscribe to
real-time data changes using the `watch()` cursor:

```javascript
// This is native MongoDB — NOT supported in Firestore MongoDB-compatible
const changeStream = db.collection("products").watch();
changeStream.on("change", (change) => {
  console.log(change);
});
```

Or via the aggregation pipeline:

```javascript
// This is also native MongoDB — NOT supported in Firestore MongoDB-compatible
db.collection("products").aggregate([{ $changeStream: {} }]);
```

**Both of these are NOT supported in Firestore with MongoDB compatibility.**

From the [official GCP supported features documentation](https://cloud.google.com/firestore/mongodb-compatibility/docs/supported-features-80):

| MongoDB Command | Supported in Firestore? |
|---|---|
| `watch` (Change Streams) | **No** |
| `$changeStream` (aggregation stage) | **No** |

### Eventarc Triggers (this is what we use)

For **both** native Firestore and Firestore with MongoDB compatibility,
the CDC mechanism is **Eventarc** — a GCP-native event routing service.
Eventarc uses Firestore's internal change detection (not MongoDB change streams)
to capture document mutations and deliver them as CloudEvents to Cloud Run Functions.

```
┌──────────────────────┐
│                      │
│  You CANNOT do this: │     db.collection("products").watch()
│  (MongoDB change     │     $changeStream aggregation stage
│   streams)           │
│                      │
└──────────────────────┘

┌──────────────────────┐
│                      │
│  You CAN do this:    │     Eventarc trigger → Cloud Run Function → Pub/Sub
│  (Eventarc CDC)      │     Event type: google.cloud.firestore.document.v1.written
│                      │
└──────────────────────┘
```

---

## 2. How CDC Works in Each Database

### Native MongoDB (for reference)

```
Application writes to MongoDB
    │
    ▼
MongoDB oplog (operations log) captures the change
    │
    ▼
Change Stream cursor reads from the oplog
    │
    ▼
Your application receives the change event in real-time
    via db.collection.watch()
```

- **Mechanism:** oplog-based change streams
- **API:** `watch()`, `$changeStream`
- **Enablement:** Requires replica set or sharded cluster (change streams
  are automatically available on replica sets)
- **Delivery:** Client-side pull model (your app holds a cursor open)

### Native Firestore (Standard Edition)

```
Application writes to Firestore via Firestore SDK / REST API
    │
    ▼
Firestore commit layer persists the write
    │
    ▼
Firestore internal event bus emits a mutation record
    │
    ▼
Eventarc service agent (subscribed) picks up the event
    │
    ▼
Eventarc packages it as a CloudEvent (protobuf payload)
    │
    ▼
Eventarc delivers it via Pub/Sub push to Cloud Run Function
```

- **Mechanism:** Firestore internal event bus + Eventarc
- **API:** Eventarc trigger (configured via `gcloud functions deploy` or Terraform)
- **Enablement:** Nothing to enable — Eventarc triggers work automatically
  when you deploy a function with a Firestore event trigger
- **Delivery:** Server-side push model (Eventarc pushes events to your function)

### Firestore with MongoDB Compatibility (Enterprise Edition)

```
Application writes to Firestore via MongoDB wire protocol (mongosh, PyMongo, etc.)
  OR via Firestore SDK / REST API
    │
    ▼
Firestore commit layer persists the write
(same commit layer regardless of which API was used to write)
    │
    ▼
Firestore internal event bus emits a mutation record
(identical to native Firestore — same internal mechanism)
    │
    ▼
Eventarc service agent picks up the event
    │
    ▼
CloudEvent delivered to Cloud Run Function
(identical CloudEvent format — same protobuf DocumentEventData)
```

- **Mechanism:** Same Firestore internal event bus + Eventarc (identical to native)
- **API:** Eventarc trigger (same configuration as native Firestore)
- **Enablement:** Nothing extra to enable for CDC. The MongoDB compatibility
  flag (`--enable-mongodb-compatible-data-access`) only affects the **data access
  layer** (enabling MongoDB wire protocol). It does NOT affect the event/CDC layer.
- **Delivery:** Server-side push model via Eventarc (identical to native)

---

## 3. Why MongoDB Change Streams Are Not Supported

Firestore with MongoDB compatibility supports **over 200 MongoDB API capabilities**
but change streams is explicitly excluded because:

1. **Architecture difference:** MongoDB change streams rely on the **oplog**
   (operation log), which is a capped collection in a replica set. Firestore
   does not have an oplog — it uses a different internal storage architecture
   derived from Google Spanner.

2. **Eventarc replaces change streams:** Google provides Eventarc as the
   server-managed, scalable alternative. Eventarc handles delivery, retries,
   security, and scaling automatically — capabilities that would need to be
   built into your application code with MongoDB change streams.

3. **No cursor-based model:** MongoDB change streams use a client-held cursor
   that requires a persistent connection. Firestore's serverless model uses
   push-based delivery instead, which fits the GCP architecture better.

### What this means for migration from MongoDB

If you're migrating from MongoDB and your application uses `watch()` or
`$changeStream`, you **cannot** port that code directly. You must replace it
with the Eventarc + Cloud Run Function pattern used in this POC.

| MongoDB Pattern | Firestore Replacement |
|---|---|
| `db.collection.watch()` | Eventarc trigger → Cloud Run Function |
| `$changeStream` aggregation | Eventarc trigger → Cloud Run Function |
| Resume tokens | Eventarc handles retry/delivery automatically |
| Change stream filters (`$match`) | Eventarc event filters (database, document path pattern) |
| `fullDocument: "updateLookup"` | CloudEvent payload includes full old + new document state |

---

## 4. Eventarc: The Only CDC Mechanism for Firestore

### How Eventarc works (both native and MongoDB-compatible)

Eventarc is a fully managed event routing service. When configured with a
Firestore trigger, it:

1. **Subscribes** to Firestore's internal change detection for a specific
   database and document path pattern
2. **Captures** every document create, update, or delete as a mutation record
3. **Packages** the mutation as a CloudEvent with a protobuf `DocumentEventData`
   payload containing both old and new document states
4. **Delivers** the CloudEvent to your Cloud Run Function via an HTTP POST
5. **Retries** on failure with exponential backoff (up to 7 days)
6. **Guarantees** at-least-once delivery

### Event type

Both native and MongoDB-compatible Firestore use the same event type:

```
google.cloud.firestore.document.v1.written
```

Individual event types are also available:

| Event Type | Trigger |
|---|---|
| `google.cloud.firestore.document.v1.created` | Document created |
| `google.cloud.firestore.document.v1.updated` | Document updated |
| `google.cloud.firestore.document.v1.deleted` | Document deleted |
| `google.cloud.firestore.document.v1.written` | Any of the above (used in this POC) |

### CloudEvent payload

The CloudEvent `data` field contains a protobuf-encoded `DocumentEventData`:

```
DocumentEventData {
  old_value: Document {       ← state BEFORE the change (null for creates)
    name: "projects/.../documents/products/prod-001"
    fields: { "name": {stringValue: "Widget"}, "price": {doubleValue: 49.99} }
    create_time: Timestamp
    update_time: Timestamp
  }
  value: Document {           ← state AFTER the change (null for deletes)
    name: "projects/.../documents/products/prod-001"
    fields: { "name": {stringValue: "Widget"}, "price": {doubleValue: 39.99} }
    create_time: Timestamp
    update_time: Timestamp
  }
}
```

This payload is **identical** regardless of whether the write was made via:
- Firestore SDK
- Firestore REST API
- Firebase Console
- MongoDB wire protocol (`mongosh`, PyMongo, etc.)

---

## 5. Do You Need to Enable Change Streams?

### Short answer: NO

There is **nothing to enable** for CDC on either native or MongoDB-compatible Firestore.

| Question | Answer |
|---|---|
| Do I need to enable change streams on native Firestore? | **No.** Eventarc triggers work automatically. |
| Do I need to enable change streams on MongoDB-compatible Firestore? | **No.** MongoDB change streams (`watch`) are not supported. Eventarc triggers work automatically. |
| Do I need to enable any API? | **Yes** — enable `eventarc.googleapis.com` (done by `setup.sh`). |
| Do I need a special flag on the database? | **No.** The `--enable-mongodb-compatible-data-access` flag only enables MongoDB wire protocol for data access. It has no effect on CDC/events. |
| Do I need to configure anything in the Firestore database for CDC? | **No.** CDC is configured entirely on the **Eventarc trigger** side (document path pattern, event type, target function). |

### What you configure (Eventarc trigger, not the database)

CDC is set up when you deploy the Cloud Run Function with Eventarc filters:

```bash
gcloud functions deploy cdc-mongo-products-handler \
  --gen2 \
  --trigger-event-filters="type=google.cloud.firestore.document.v1.written" \
  --trigger-event-filters="database=tb-catalog-mongodb" \
  --trigger-event-filters-path-pattern="document=products/{docId}" \
  --trigger-location=nam5 \
  ...
```

The trigger configuration specifies:
- **Event type:** `written` (captures create, update, delete)
- **Database:** `tb-catalog-mongodb` (the MongoDB-compatible database)
- **Document pattern:** `products/{docId}` (which collection to watch)
- **Trigger location:** `nam5` (must match database location)

---

## 6. Comparison: Native MongoDB vs Firestore MongoDB-Compatible vs Native Firestore

| Feature | Native MongoDB | Firestore (MongoDB Compat) | Firestore (Native) |
|---|---|---|---|
| **CDC mechanism** | Change Streams (`watch`) | Eventarc triggers | Eventarc triggers |
| **`watch()` supported** | Yes | **No** | N/A |
| **`$changeStream` supported** | Yes | **No** | N/A |
| **Enable change streams?** | Requires replica set | Nothing to enable | Nothing to enable |
| **Delivery model** | Client pull (cursor) | Server push (CloudEvent → HTTP) | Server push (CloudEvent → HTTP) |
| **Retry handling** | Application responsibility | Eventarc manages retries | Eventarc manages retries |
| **Delivery guarantee** | At-least-once | At-least-once | At-least-once |
| **Ordering** | Guaranteed per shard | **Not guaranteed** | **Not guaranteed** |
| **Resume tokens** | Yes (manual) | N/A (Eventarc handles) | N/A (Eventarc handles) |
| **Full document on update** | Optional (`updateLookup`) | Always included (old + new) | Always included (old + new) |
| **Filter changes** | `$match` in pipeline | Eventarc event filters | Eventarc event filters |
| **Scales independently** | No (tied to app) | Yes (Eventarc + Cloud Run) | Yes (Eventarc + Cloud Run) |
| **Database edition** | N/A | Enterprise (required) | Standard or Enterprise |
| **Data access protocols** | MongoDB wire protocol | MongoDB wire protocol + Firestore API | Firestore API only |

---

## 7. MongoDB-Compatible Firestore Setup Details

### Database creation

```bash
gcloud firestore databases create \
  --database=tb-catalog-mongodb \
  --location=nam5 \
  --edition=enterprise \
  --enable-mongodb-compatible-data-access
```

| Flag | Purpose |
|---|---|
| `--database=tb-catalog-mongodb` | Named database (must be 4–63 chars, lowercase, letters/numbers/hyphens) |
| `--location=nam5` | US multi-region (must match Eventarc trigger location) |
| `--edition=enterprise` | Required for MongoDB compatibility |
| `--enable-mongodb-compatible-data-access` | Enables MongoDB wire protocol access |

### What `--enable-mongodb-compatible-data-access` does

This flag **only** enables the MongoDB wire protocol endpoint on the database.
It allows connections from:
- `mongosh` (MongoDB Shell)
- PyMongo (Python MongoDB driver)
- Mongoose (Node.js MongoDB ODM)
- MongoDB Compass (GUI)
- Any MongoDB 4.0–8.0 compatible driver

It does **not**:
- Enable or disable change streams (they're not supported regardless)
- Change how Eventarc captures events
- Modify the CloudEvent payload format
- Affect the Firestore SDK access (still works)

### Deployed resources

| Resource | Name | Purpose |
|---|---|---|
| Firestore Database | `tb-catalog-mongodb` | Enterprise + MongoDB API enabled |
| Cloud Run Function | `cdc-mongo-products-handler` | CDC for `products` collection |
| Cloud Run Function | `cdc-mongo-variants-handler` | CDC for `variants` collection |
| Cloud Run Function | `cdc-mongo-skus-handler` | CDC for `skus` collection |
| Eventarc Triggers | auto-created per function | Routes Firestore events to functions |
| Pub/Sub Topic | `firestore-mongodb-cdc-events` | Receives CDC messages |
| Pub/Sub Subscription | `firestore-mongodb-cdc-events-sub` | For pulling/testing CDC messages |

### Full deployment

```bash
chmod +x scripts/setup-mongodb-compat.sh
./scripts/setup-mongodb-compat.sh
```

---

## 8. Connecting with MongoDB Tools

### Get connection string

```bash
gcloud firestore databases describe --database=tb-catalog-mongodb \
  --format='value(mongoConfig.connectionString)'
```

### Connect with mongosh

```bash
mongosh "$(gcloud firestore databases describe --database=tb-catalog-mongodb \
  --format='value(mongoConfig.connectionString)')" \
  --username "$(gcloud auth print-access-token)" \
  --password dummy \
  --authMechanism PLAIN
```

### Connect with PyMongo (Python)

```python
import subprocess
from pymongo import MongoClient

connection_string = subprocess.check_output([
    "gcloud", "firestore", "databases", "describe",
    "--database=tb-catalog-mongodb",
    "--format=value(mongoConfig.connectionString)"
]).decode().strip()

access_token = subprocess.check_output([
    "gcloud", "auth", "print-access-token"
]).decode().strip()

client = MongoClient(
    connection_string,
    username=access_token,
    password="dummy",
    authMechanism="PLAIN",
)

db = client["tb-catalog-mongodb"]
db.products.insert_one({"name": "Widget", "price": 9.99})
```

### Connect with MongoDB Compass (GUI)

1. Get the connection string (command above)
2. Open MongoDB Compass
3. Paste the connection string
4. Set Authentication to PLAIN
5. Username: paste the output of `gcloud auth print-access-token`
6. Password: `dummy`
7. Connect

---

## 9. Testing CDC Events via mongosh

After deploying with `setup-mongodb-compat.sh`, connect with mongosh and
write documents. CDC events will flow through Eventarc to Pub/Sub automatically.

```javascript
// ── Connect (see section 8) ──

// Switch to the database
use tb-catalog-mongodb

// ── CREATE ──────────────────────────────────────────────
db.products.insertOne({
  name: "Wireless Keyboard",
  brand: "Logitech",
  category: "Electronics",
  price: 49.99,
  active: true
});
// Wait ~10-30 seconds for event propagation

// ── UPDATE ──────────────────────────────────────────────
db.products.updateOne(
  { name: "Wireless Keyboard" },
  { $set: { price: 39.99, active: false } }
);

// ── DELETE ──────────────────────────────────────────────
db.products.deleteOne({ name: "Wireless Keyboard" });

// ── Test variants collection ────────────────────────────
db.variants.insertOne({
  product_id: "prod-001",
  color: "Black",
  size: "Standard",
  sku_count: 3
});

// ── Test skus collection ────────────────────────────────
db.skus.insertOne({
  variant_id: "var-001",
  sku_code: "KB-BLK-STD-001",
  quantity: 150,
  warehouse: "US-WEST-1"
});
```

Then pull CDC messages:

```bash
gcloud pubsub subscriptions pull firestore-mongodb-cdc-events-sub \
  --auto-ack --limit=10
```

The CDC messages are **identical in format** whether the write came from
mongosh, PyMongo, Firestore SDK, or the Firebase Console. Example:

```json
{
  "event_id": "abc123",
  "event_type": "CREATE",
  "event_time": "2026-04-07T16:00:00Z",
  "source": "//firestore.googleapis.com/projects/sand-480914/databases/tb-catalog-mongodb",
  "database": "tb-catalog-mongodb",
  "document_path": "products/DOCUMENT_ID",
  "collection": "products",
  "document_id": "DOCUMENT_ID",
  "old_data": null,
  "new_data": {
    "name": "Wireless Keyboard",
    "brand": "Logitech",
    "category": "Electronics",
    "price": 49.99,
    "active": true
  }
}
```

---

## 10. Limitations and Unsupported MongoDB Features

### CDC-related limitations

| MongoDB Feature | Supported? | Alternative |
|---|---|---|
| `db.collection.watch()` | **No** | Eventarc trigger |
| `$changeStream` aggregation | **No** | Eventarc trigger |
| Resume tokens | **No** | Eventarc manages delivery/retry |
| Pre-image / post-image | **No** | Eventarc provides full old + new document |
| Change stream filters | **No** | Eventarc event filters (database, document path) |

### Other notable unsupported features

| Feature | Supported? |
|---|---|
| Retryable writes | **No** (use `retryWrites=false`) |
| Geospatial queries | **No** |
| `$merge` / `$out` stages | **No** |
| `$graphLookup` | **No** |
| Wildcard indexes | **No** |
| Text indexes / `$text` | **No** |
| Trigonometry operators | **No** |
| `$accumulator` (custom) | **No** |
| Decimal128 arithmetic | **No** |
| Max document size | 4 MiB (vs MongoDB's 16 MiB) |
| Max nesting depth | 20 levels |

### Supported features (highlights)

| Feature | Supported? |
|---|---|
| CRUD operations | Yes |
| `find`, `insert`, `update`, `delete` | Yes |
| Aggregation pipeline (200+ operators) | Yes |
| `$lookup` (joins) | Yes |
| `$facet` | Yes |
| `$unionWith` | Yes |
| Compound indexes | Yes |
| Unique indexes | Yes |
| TTL indexes | Yes |
| Transactions | Yes |
| Sessions | Yes |

---

## 11. Pricing: Standard vs Enterprise Edition

MongoDB compatibility **requires Enterprise edition**, which has different pricing:

| Dimension | Standard (native) | Enterprise (MongoDB compat) |
|---|---|---|
| Document reads | $0.036 / 100K | $0.036 / 100K |
| Document writes | $0.108 / 100K | $0.108 / 100K |
| Document deletes | $0.012 / 100K | $0.012 / 100K |
| Storage | $0.108 / GiB/month | $0.108 / GiB/month |
| Free tier | 1 GiB storage, 50K reads/day, 20K writes/day | Same free tier (1 database per project) |
| PITR (point-in-time recovery) | Not included | Included |
| CMEK encryption | Not included | Included |
| SLA | 99.999% (multi-region) | 99.999% (multi-region) |

> **Note:** Enterprise edition pricing may vary. Check
> [cloud.google.com/firestore/pricing](https://cloud.google.com/firestore/pricing)
> for current rates.

### Cost impact on this POC

For low-volume POC usage, both editions stay within the free tier. The
Enterprise edition adds no significant cost for testing purposes.

---

## 12. FAQ

### Q: Do I need to enable change streams for native Firestore CDC?

**No.** Native Firestore does not have a "change streams" feature to enable.
CDC is handled entirely by Eventarc triggers, which are configured when you
deploy a Cloud Run Function with Firestore event filters. No database-level
configuration is needed.

### Q: Do I need to enable change streams for MongoDB-compatible Firestore CDC?

**No.** MongoDB change streams (`watch()`, `$changeStream`) are **not supported**
in Firestore with MongoDB compatibility. CDC uses the same Eventarc mechanism
as native Firestore. The `--enable-mongodb-compatible-data-access` flag only
enables MongoDB wire protocol for data access — it has no effect on CDC.

### Q: Is MongoDB change streams support coming in a future release?

As of April 2026, there is no public announcement about MongoDB change streams
support for Firestore. The official supported features page explicitly lists
`watch` (Change Streams) as **No**. Eventarc is the recommended and only
available CDC mechanism.

### Q: If I write via mongosh, will Eventarc capture the event?

**Yes.** Eventarc captures all document mutations regardless of which API was
used to write. Whether you write via mongosh, PyMongo, Firestore SDK, REST API,
or the Firebase Console — the same Eventarc trigger fires and the same
CloudEvent payload is delivered to your function.

### Q: Is the CloudEvent payload different for MongoDB-compatible databases?

**No.** The CloudEvent payload format is identical for both native and
MongoDB-compatible Firestore databases. The same `DocumentEventData` protobuf
is used. The same Cloud Function code processes events from both database types.

### Q: Can I run both native and MongoDB-compatible pipelines side by side?

**Yes.** This POC includes separate scripts for each:
- `scripts/setup.sh` — native Firestore with `(default)` database
- `scripts/setup-mongodb-compat.sh` — MongoDB-compatible with `tb-catalog-mongodb` database

They use separate databases, separate Pub/Sub topics, and separate function
names. They can run simultaneously.

### Q: What happens if I try `db.collection.watch()` in mongosh?

You'll get an error:

```
MongoServerError: watch (Change Streams) is not supported
```

Use Eventarc triggers instead.

---

## Related Files

| File | Description |
|---|---|
| `scripts/setup-mongodb-compat.sh` | Deploy the MongoDB-compatible CDC pipeline |
| `scripts/teardown-mongodb-compat.sh` | Clean up MongoDB-compatible resources |
| `scripts/setup.sh` | Deploy the native Firestore CDC pipeline |
| `cloud-function/main.py` | Shared function code (works for both modes) |
| [README.md](README.md) | Main project overview |
| [IAM_PERMISSIONS.md](IAM_PERMISSIONS.md) | Service accounts and IAM roles |
| [DEVOPS_GUIDE.md](DEVOPS_GUIDE.md) | DevOps operational runbook |
