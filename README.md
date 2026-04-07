# Firestore CDC → Eventarc → Cloud Run Functions → Pub/Sub

A proof-of-concept demonstrating **Change Data Capture (CDC)** from Cloud Firestore,
routed through Eventarc to 2nd-generation Cloud Run Functions that publish structured
CDC events to a Google Cloud Pub/Sub topic.

---

## Project Details

| Parameter | Value |
|---|---|
| **GCP Project ID** | `sand-480914` |
| **GCP Project Number** | `514691775054` |
| **Owner** | `udayabalugudavalli@gmail.com` |
| **Billing Account** | `01C6A4-1F278B-30A0A1` |
| **Firestore Database** | `(default)` |
| **Firestore Location** | `nam5` (US multi-region) |
| **Function Region** | `us-central1` |
| **Eventarc Trigger Location** | `nam5` |
| **Pub/Sub Topic** | `firestore-cdc-events` |
| **Pub/Sub Subscription** | `firestore-cdc-events-sub` |
| **Runtime** | Python 3.12 |

---

## Architecture

```
┌───────────────────────────┐
│     Cloud Firestore       │
│     Database: (default)   │
│     Location: nam5        │
│                           │
│  ┌─ products/{docId}      │
│  ├─ variants/{docId}      │
│  └─ skus/{docId}          │
└─────────┬─────────────────┘
          │  Firestore change streams
          │  (create / update / delete)
          ▼
┌───────────────────────────┐
│       Eventarc            │
│       Location: nam5      │
│                           │
│  3 triggers:              │
│  ┌─ cdc-products-handler  │
│  ├─ cdc-variants-handler  │
│  └─ cdc-skus-handler      │
└─────────┬─────────────────┘
          │  CloudEvent (protobuf)
          │  type: google.cloud.firestore.
          │        document.v1.written
          ▼
┌───────────────────────────┐
│   Cloud Run Functions     │
│   Region: us-central1     │
│   (2nd gen, Python 3.12)  │
│                           │
│  3 functions:             │
│  ┌─ cdc-products-handler  │
│  ├─ cdc-variants-handler  │
│  └─ cdc-skus-handler      │
│                           │
│  Shared source code:      │
│  cloud-function/main.py   │
└─────────┬─────────────────┘
          │  JSON CDC message
          │  + message attributes
          ▼
┌───────────────────────────┐
│      Cloud Pub/Sub        │
│                           │
│  Topic: firestore-cdc-    │
│         events            │
│  Sub:   firestore-cdc-    │
│         events-sub        │
└───────────────────────────┘
```

### Event Flow (step by step)

1. A document is **created**, **updated**, or **deleted** in the `products`, `variants`,
   or `skus` collection within the `(default)` Firestore database.
2. Firestore emits a change stream event of type `google.cloud.firestore.document.v1.written`.
3. **Eventarc** (running in `nam5` to match the Firestore database location) picks up the
   event and routes it to the corresponding Cloud Run Function as a **CloudEvent**.
4. The **Cloud Run Function** (running in `us-central1`):
   - Parses the protobuf payload (`DocumentEventData`) from the CloudEvent
   - Determines the change type: `CREATE`, `UPDATE`, or `DELETE`
   - Extracts and flattens old/new document field values from Firestore's internal
     `{typeValue: val}` format into simple JSON key-value pairs
   - Identifies which fields changed (for `UPDATE` events)
   - Publishes a structured CDC JSON message to the **Pub/Sub** topic `firestore-cdc-events`
     with filterable message attributes (`event_type`, `collection`, `document_id`)

### Deployed Resources

| Resource | Name | Location |
|---|---|---|
| Cloud Run Function | `cdc-products-handler` | `us-central1` |
| Cloud Run Function | `cdc-variants-handler` | `us-central1` |
| Cloud Run Function | `cdc-skus-handler` | `us-central1` |
| Eventarc Trigger | `cdc-products-handler-*` | `nam5` |
| Eventarc Trigger | `cdc-variants-handler-*` | `nam5` |
| Eventarc Trigger | `cdc-skus-handler-*` | `nam5` |
| Pub/Sub Topic | `firestore-cdc-events` | Global |
| Pub/Sub Subscription | `firestore-cdc-events-sub` | Global |
| Service Account | `firestore-cdc-function-sa` | Project |
| Service Account | `firestore-cdc-eventarc-sa` | Project |

---

## Project Structure

```
firestore-cdc-eventarc-poc/
│
├── README.md                        ← This file — architecture & setup guide
├── IAM_PERMISSIONS.md               ← IAM roles, service accounts, gcloud commands
├── DEVOPS_GUIDE.md                  ← DevOps runbook: deploy, monitor, scale, troubleshoot
│
├── cloud-function/
│   ├── main.py                      ← Cloud Run Function source code (shared by all 3)
│   └── requirements.txt             ← Python dependencies
│
├── scripts/
│   ├── setup.sh                     ← One-command setup via gcloud CLI
│   └── teardown.sh                  ← Clean up all GCP resources
│
├── terraform/
│   ├── providers.tf                 ← Terraform + Google provider configuration
│   ├── variables.tf                 ← Input variables with defaults
│   ├── main.tf                      ← All GCP resources (APIs, DB, Pub/Sub, IAM, functions)
│   ├── outputs.tf                   ← Output values (URIs, SA emails, topic IDs)
│   └── terraform.tfvars.example     ← Example variable values for sand-480914
│
└── .gitignore                       ← Ignores .terraform, tfstate, venv, .idea, etc.
```

---

## Prerequisites

1. **Google Cloud SDK** (`gcloud` CLI) installed and authenticated:
   ```bash
   gcloud auth login udayabalugudavalli@gmail.com
   gcloud config set project sand-480914
   ```

2. **Billing enabled** on project `sand-480914` (billing account `01C6A4-1F278B-30A0A1`).

3. **Terraform >= 1.5** (only if deploying via Terraform).

---

## Deployment Option 1 — gcloud CLI

```bash
# Make scripts executable
chmod +x scripts/*.sh

# Run full setup (enables APIs, creates Firestore, Pub/Sub, SAs, IAM, deploys 3 functions)
./scripts/setup.sh
```

The script is **idempotent** — re-running it safely skips resources that already exist.

### What the setup script does

| Step | Action |
|---|---|
| 1 | Sets active project to `sand-480914` |
| 2 | Enables 8 GCP APIs (Compute, Firestore, Pub/Sub, Eventarc, Cloud Functions, Cloud Run, Cloud Build, Artifact Registry) |
| 3 | Creates Firestore `(default)` database in Native mode at `nam5` |
| 4 | Creates Pub/Sub topic `firestore-cdc-events` and subscription `firestore-cdc-events-sub` |
| 5 | Creates 2 custom service accounts (function runtime SA + Eventarc trigger SA) |
| 6 | Grants 7 IAM role bindings (see [IAM_PERMISSIONS.md](IAM_PERMISSIONS.md)) |
| 7 | Deploys 3 Cloud Run Functions with Firestore Eventarc triggers |
| 8 | Prints summary with resource names and verification commands |

---

## Deployment Option 2 — Terraform

```bash
cd terraform

# Copy and customize variables
cp terraform.tfvars.example terraform.tfvars

# Authenticate
gcloud auth application-default login

# Deploy
terraform init
terraform plan
terraform apply
```

Terraform manages the same resources as the shell script but as infrastructure-as-code
with state management, drift detection, and plan previews.

---

## Testing the Pipeline

### 1. Write a document via the Firebase Console

1. Open [Firestore Console](https://console.cloud.google.com/firestore/databases/-default-/data?project=sand-480914)
2. Click **Start collection** → name it `products`
3. Add a document with fields like `name` (string), `price` (number)
4. Click **Save**

### 2. Pull CDC messages from Pub/Sub

```bash
gcloud pubsub subscriptions pull firestore-cdc-events-sub --auto-ack --limit=10
```

### 3. Check function logs

```bash
gcloud functions logs read cdc-products-handler --gen2 --region=us-central1 --limit=20
```

---

## CDC Message Format

Each Pub/Sub message contains a JSON body with the following structure:

### CREATE event

```json
{
  "event_id": "aec05ef4-...",
  "event_type": "CREATE",
  "event_time": "2026-04-07T15:30:00.000Z",
  "source": "//firestore.googleapis.com/projects/sand-480914/databases/(default)",
  "database": "(default)",
  "document_path": "products/prod-001",
  "collection": "products",
  "document_id": "prod-001",
  "old_data": null,
  "new_data": {
    "name": "Wireless Keyboard",
    "brand": "Logitech",
    "price": 49.99,
    "active": true
  }
}
```

### UPDATE event

```json
{
  "event_id": "bf92c1a7-...",
  "event_type": "UPDATE",
  "event_time": "2026-04-07T15:31:00.000Z",
  "source": "//firestore.googleapis.com/projects/sand-480914/databases/(default)",
  "database": "(default)",
  "document_path": "products/prod-001",
  "collection": "products",
  "document_id": "prod-001",
  "old_data": {
    "name": "Wireless Keyboard",
    "brand": "Logitech",
    "price": 49.99,
    "active": true
  },
  "new_data": {
    "name": "Wireless Keyboard",
    "brand": "Logitech",
    "price": 39.99,
    "active": false
  },
  "changed_fields": ["active", "price"]
}
```

### DELETE event

```json
{
  "event_id": "c4d8e3f2-...",
  "event_type": "DELETE",
  "event_time": "2026-04-07T15:32:00.000Z",
  "source": "//firestore.googleapis.com/projects/sand-480914/databases/(default)",
  "database": "(default)",
  "document_path": "products/prod-001",
  "collection": "products",
  "document_id": "prod-001",
  "old_data": {
    "name": "Wireless Keyboard",
    "brand": "Logitech",
    "price": 39.99,
    "active": false
  },
  "new_data": null
}
```

### Pub/Sub Message Attributes

Each message includes attributes for server-side filtering on subscriptions:

| Attribute | Type | Example Values |
|---|---|---|
| `event_type` | string | `CREATE`, `UPDATE`, `DELETE` |
| `collection` | string | `products`, `variants`, `skus` |
| `document_id` | string | `prod-001`, `var-abc`, `sku-xyz` |

Example Pub/Sub subscription filter:

```
attributes.collection = "products" AND attributes.event_type = "UPDATE"
```

---

## Cloud Function Code Overview

The function (`cloud-function/main.py`) is a single entry point shared by all 3 deployed
functions. Key processing steps:

1. **Parse protobuf** — `DocumentEventData` from `google.events.cloud.firestore_v1`
   deserializes the binary CloudEvent payload into old/new document states.

2. **Flatten Firestore values** — Converts Firestore's internal type format
   (`{"stringValue": "foo"}`, `{"integerValue": "42"}`) into native Python types
   (`"foo"`, `42`). Handles all Firestore types: string, integer, double, boolean,
   timestamp, null, array, map, geoPoint, reference, bytes.

3. **Determine change type** — Based on presence of old/new document states:
   - `new_data` only → `CREATE`
   - Both `old_data` and `new_data` → `UPDATE`
   - `old_data` only → `DELETE`

4. **Compute changed fields** — For `UPDATE` events, compares old and new data
   to produce a list of field names that changed.

5. **Publish to Pub/Sub** — Serializes the CDC event as JSON and publishes to the
   `firestore-cdc-events` topic with message attributes.

### Dependencies

| Package | Version | Purpose |
|---|---|---|
| `functions-framework` | >= 3.0.0 | Cloud Functions entry point framework |
| `google-cloud-pubsub` | >= 2.0.0 | Pub/Sub publisher client |
| `google-events` | >= 0.12.0 | Firestore `DocumentEventData` protobuf definitions |

---

## Adding or Removing Collections

### gcloud CLI

Edit the `COLLECTIONS` array in `scripts/setup.sh`:

```bash
COLLECTIONS=("products" "variants" "skus" "categories" "prices")
```

Then re-run `./scripts/setup.sh`. New functions will be deployed; existing ones
will be updated in place.

### Terraform

Edit `collections` in `terraform.tfvars`:

```hcl
collections = ["products", "variants", "skus", "categories", "prices"]
```

Then run `terraform apply`.

---

## Cleanup

### gcloud CLI

```bash
./scripts/teardown.sh
```

This deletes: all 3 Cloud Run Functions, Eventarc triggers, Pub/Sub topic and
subscription, IAM bindings, service accounts, and the GCS source bucket.
The Firestore database is **not** deleted to avoid data loss.

### Terraform

```bash
cd terraform && terraform destroy
```

---

## Firestore with MongoDB Compatibility (Separate Pipeline)

In addition to the native Firestore pipeline above, this project includes a
**separate setup** for Firestore with MongoDB-compatible API access. This uses
the **Enterprise edition** and allows you to read/write data using MongoDB
drivers (`mongosh`, PyMongo, Mongoose, etc.) while still getting CDC events
through the same Eventarc mechanism.

### Key Differences from Native Firestore

| Aspect | Native Firestore | MongoDB Compatible |
|---|---|---|
| **Database edition** | Standard | Enterprise |
| **Database name** | `(default)` | `tb-catalog-mongodb` |
| **Data access** | Firestore SDK / REST API | MongoDB wire protocol + Firestore SDK |
| **Client tools** | Firebase Console, gcloud | `mongosh`, MongoDB Compass, any MongoDB driver |
| **CDC mechanism** | Eventarc (identical) | Eventarc (identical) |
| **Event format** | CloudEvent + protobuf (identical) | CloudEvent + protobuf (identical) |
| **Function code** | `cloud-function/main.py` (shared) | `cloud-function/main.py` (shared) |
| **Pub/Sub topic** | `firestore-cdc-events` | `firestore-mongodb-cdc-events` |
| **Function names** | `cdc-{collection}-handler` | `cdc-mongo-{collection}-handler` |
| **Pricing** | Standard Firestore rates | Enterprise rates (higher) |

### Deploy MongoDB-Compatible Pipeline

```bash
chmod +x scripts/setup-mongodb-compat.sh
./scripts/setup-mongodb-compat.sh
```

### Connect with mongosh

```bash
# Get the connection string
gcloud firestore databases describe --database=tb-catalog-mongodb \
  --format='value(mongoConfig.connectionString)'

# Connect using mongosh
mongosh "$(gcloud firestore databases describe --database=tb-catalog-mongodb \
  --format='value(mongoConfig.connectionString)')" \
  --username "$(gcloud auth print-access-token)" \
  --password dummy \
  --authMechanism PLAIN
```

### Test CDC via mongosh

```javascript
// Inside mongosh — insert a product
db.products.insertOne({
  name: "Wireless Mouse",
  brand: "Logitech",
  price: 29.99,
  active: true
});

// Update it
db.products.updateOne(
  { name: "Wireless Mouse" },
  { $set: { price: 24.99, active: false } }
);

// Delete it
db.products.deleteOne({ name: "Wireless Mouse" });
```

Then pull CDC messages:

```bash
gcloud pubsub subscriptions pull firestore-mongodb-cdc-events-sub --auto-ack --limit=10
```

### Cleanup MongoDB-Compatible Pipeline

```bash
./scripts/teardown-mongodb-compat.sh
```

### Running Both Pipelines Side by Side

Both pipelines can run simultaneously — they use separate databases, separate
Pub/Sub topics, and separate Cloud Run Functions. The only shared resources are
the service accounts and IAM bindings (which apply at the project level).

| Resource | Native Pipeline | MongoDB Pipeline |
|---|---|---|
| Database | `(default)` | `tb-catalog-mongodb` |
| Functions | `cdc-products-handler`, etc. | `cdc-mongo-products-handler`, etc. |
| Pub/Sub Topic | `firestore-cdc-events` | `firestore-mongodb-cdc-events` |
| Pub/Sub Sub | `firestore-cdc-events-sub` | `firestore-mongodb-cdc-events-sub` |

---

## Project Structure (Updated)

```
firestore-cdc-eventarc-poc/
│
├── README.md                            ← This file
├── IAM_PERMISSIONS.md                   ← IAM roles & service accounts
├── DEVOPS_GUIDE.md                      ← DevOps runbook
│
├── cloud-function/
│   ├── main.py                          ← Shared function code (works for both modes)
│   └── requirements.txt                 ← Python dependencies
│
├── scripts/
│   ├── setup.sh                         ← Native Firestore CDC setup
│   ├── teardown.sh                      ← Native Firestore CDC teardown
│   ├── setup-mongodb-compat.sh          ← MongoDB-compatible Firestore CDC setup
│   └── teardown-mongodb-compat.sh       ← MongoDB-compatible Firestore CDC teardown
│
├── terraform/
│   ├── providers.tf
│   ├── variables.tf
│   ├── main.tf                          ← Native Firestore resources
│   ├── outputs.tf
│   └── terraform.tfvars.example
│
└── .gitignore
```

---

## Related Documentation

| Document | Description |
|---|---|
| [IAM_PERMISSIONS.md](IAM_PERMISSIONS.md) | All service accounts, IAM roles, gcloud commands, and troubleshooting |
| [DEVOPS_GUIDE.md](DEVOPS_GUIDE.md) | DevOps runbook: deployment, monitoring, alerting, scaling, and incident response |
| [MONGODB_COMPAT_README.md](MONGODB_COMPAT_README.md) | MongoDB-compatible Firestore: CDC mechanism, change streams vs Eventarc, setup, limitations |
| [CDC_OPTIONS.md](CDC_OPTIONS.md) | All CDC options evaluated: fault tolerance, scalability, latency, cost, and recommendation |

---

## GCP Console Links

| Resource | URL |
|---|---|
| Firestore | [console.cloud.google.com/firestore](https://console.cloud.google.com/firestore/databases/-default-/data?project=sand-480914) |
| Cloud Run Functions | [console.cloud.google.com/functions](https://console.cloud.google.com/functions/list?project=sand-480914) |
| Eventarc Triggers | [console.cloud.google.com/eventarc/triggers](https://console.cloud.google.com/eventarc/triggers?project=sand-480914) |
| Pub/Sub Topics | [console.cloud.google.com/cloudpubsub](https://console.cloud.google.com/cloudpubsub/topic/list?project=sand-480914) |
| Cloud Run Services | [console.cloud.google.com/run](https://console.cloud.google.com/run?project=sand-480914) |
| IAM & Admin | [console.cloud.google.com/iam-admin](https://console.cloud.google.com/iam-admin/iam?project=sand-480914) |
| Logs Explorer | [console.cloud.google.com/logs](https://console.cloud.google.com/logs?project=sand-480914) |
| Billing | [console.cloud.google.com/billing](https://console.cloud.google.com/billing/01C6A4-1F278B-30A0A1/manage) |
