# DevOps Guide — Firestore CDC Pipeline

Operational runbook for deploying, monitoring, scaling, and maintaining the
Firestore CDC → Eventarc → Cloud Run Functions → Pub/Sub pipeline.

---

## Project Details

| Parameter | Value |
|---|---|
| **Project ID** | `sand-480914` |
| **Project Number** | `514691775054` |
| **Billing Account** | `01C6A4-1F278B-30A0A1` |
| **Firestore Database** | `(default)` — Native mode, `nam5` |
| **Function Region** | `us-central1` |
| **Trigger Location** | `nam5` |

---

## Table of Contents

1. [Infrastructure Overview](#1-infrastructure-overview)
2. [GCP APIs Required](#2-gcp-apis-required)
3. [Deployment — gcloud CLI](#3-deployment--gcloud-cli)
4. [Deployment — Terraform](#4-deployment--terraform)
5. [Service Accounts & IAM Setup](#5-service-accounts--iam-setup)
6. [Function Deployment Details](#6-function-deployment-details)
7. [Monitoring & Observability](#7-monitoring--observability)
8. [Alerting Configuration](#8-alerting-configuration)
9. [Scaling & Performance](#9-scaling--performance)
10. [CI/CD Pipeline Integration](#10-cicd-pipeline-integration)
11. [Disaster Recovery & Rollback](#11-disaster-recovery--rollback)
12. [Cost Management](#12-cost-management)
13. [Security Checklist](#13-security-checklist)
14. [Operational Runbook](#14-operational-runbook)
15. [Resource Cleanup](#15-resource-cleanup)

---

## 1. Infrastructure Overview

### Resources Managed

| Resource Type | Name | Location | Count |
|---|---|---|---|
| Firestore Database | `(default)` | `nam5` | 1 |
| Cloud Run Function | `cdc-{collection}-handler` | `us-central1` | 3 |
| Eventarc Trigger | auto-named per function | `nam5` | 3 |
| Pub/Sub Topic | `firestore-cdc-events` | Global | 1 |
| Pub/Sub Subscription | `firestore-cdc-events-sub` | Global | 1 |
| Service Account | `firestore-cdc-function-sa` | Project | 1 |
| Service Account | `firestore-cdc-eventarc-sa` | Project | 1 |
| GCS Bucket | `sand-480914-cdc-function-source` | `us-central1` | 1 (Terraform only) |

### Collections Monitored

| Collection | Function | Document Pattern |
|---|---|---|
| `products` | `cdc-products-handler` | `products/{docId}` |
| `variants` | `cdc-variants-handler` | `variants/{docId}` |
| `skus` | `cdc-skus-handler` | `skus/{docId}` |

---

## 2. GCP APIs Required

All 8 APIs must be enabled before deployment:

```bash
gcloud services enable \
  compute.googleapis.com \
  firestore.googleapis.com \
  pubsub.googleapis.com \
  eventarc.googleapis.com \
  cloudfunctions.googleapis.com \
  run.googleapis.com \
  cloudbuild.googleapis.com \
  artifactregistry.googleapis.com \
  --project=sand-480914
```

Verify enabled APIs:

```bash
gcloud services list --enabled --project=sand-480914 \
  --filter="name:(firestore OR pubsub OR eventarc OR cloudfunctions OR run OR cloudbuild OR artifactregistry OR compute)" \
  --format="table(name, title)"
```

---

## 3. Deployment — gcloud CLI

### First-time setup

```bash
# Authenticate
gcloud auth login udayabalugudavalli@gmail.com
gcloud config set project sand-480914

# Clone repo and deploy
git clone <repo-url>
cd firestore-cdc-eventarc-poc
chmod +x scripts/*.sh
./scripts/setup.sh
```

### Redeployment (code changes only)

When only `cloud-function/main.py` or `requirements.txt` changes:

```bash
# Redeploy a single function
gcloud functions deploy cdc-products-handler \
  --gen2 \
  --runtime=python312 \
  --region=us-central1 \
  --source=./cloud-function \
  --entry-point=on_firestore_change \
  --build-service-account="projects/sand-480914/serviceAccounts/firestore-cdc-function-sa@sand-480914.iam.gserviceaccount.com" \
  --quiet

# Or redeploy all 3
for col in products variants skus; do
  gcloud functions deploy "cdc-${col}-handler" \
    --gen2 --runtime=python312 --region=us-central1 \
    --source=./cloud-function --entry-point=on_firestore_change \
    --build-service-account="projects/sand-480914/serviceAccounts/firestore-cdc-function-sa@sand-480914.iam.gserviceaccount.com" \
    --quiet
done
```

---

## 4. Deployment — Terraform

### Initial deployment

```bash
cd terraform
cp terraform.tfvars.example terraform.tfvars
gcloud auth application-default login

terraform init
terraform plan -out=tfplan
terraform apply tfplan
```

### Updating infrastructure

```bash
terraform plan -out=tfplan
terraform apply tfplan
```

### Importing existing resources

If resources were created via gcloud and you want to manage them with Terraform:

```bash
terraform import google_firestore_database.catalog "(default)"
terraform import google_pubsub_topic.cdc_topic "projects/sand-480914/topics/firestore-cdc-events"
terraform import google_service_account.function_runtime "projects/sand-480914/serviceAccounts/firestore-cdc-function-sa@sand-480914.iam.gserviceaccount.com"
terraform import google_service_account.eventarc_trigger "projects/sand-480914/serviceAccounts/firestore-cdc-eventarc-sa@sand-480914.iam.gserviceaccount.com"
```

---

## 5. Service Accounts & IAM Setup

See [IAM_PERMISSIONS.md](IAM_PERMISSIONS.md) for the complete reference.

### Quick verification

```bash
# List custom service accounts
gcloud iam service-accounts list --project=sand-480914 \
  --filter="email:firestore-cdc" \
  --format="table(email, displayName)"

# Check function SA roles
gcloud projects get-iam-policy sand-480914 \
  --flatten="bindings[].members" \
  --filter="bindings.members:firestore-cdc-function-sa" \
  --format="table(bindings.role)"

# Check eventarc SA roles
gcloud projects get-iam-policy sand-480914 \
  --flatten="bindings[].members" \
  --filter="bindings.members:firestore-cdc-eventarc-sa" \
  --format="table(bindings.role)"
```

### Required IAM bindings (7 total)

| # | Service Account | Role |
|---|---|---|
| 1 | `firestore-cdc-function-sa` | `roles/pubsub.publisher` |
| 2 | `firestore-cdc-function-sa` | `roles/logging.logWriter` |
| 3 | `firestore-cdc-function-sa` | `roles/artifactregistry.writer` |
| 4 | `firestore-cdc-function-sa` | `roles/storage.objectAdmin` |
| 5 | `firestore-cdc-eventarc-sa` | `roles/eventarc.eventReceiver` |
| 6 | `firestore-cdc-eventarc-sa` | `roles/run.invoker` |
| 7 | `service-514691775054@gcp-sa-pubsub.iam.gserviceaccount.com` | `roles/iam.serviceAccountTokenCreator` |

---

## 6. Function Deployment Details

### Function configuration

| Parameter | Value |
|---|---|
| **Generation** | 2nd gen (Cloud Run-backed) |
| **Runtime** | Python 3.12 |
| **Entry point** | `on_firestore_change` |
| **Memory** | 256 MiB |
| **Timeout** | 60 seconds |
| **Max instances** | 10 |
| **Min instances** | 0 |
| **Concurrency** | 1 (default for event-driven) |
| **Event type** | `google.cloud.firestore.document.v1.written` |
| **Retry policy** | `RETRY_POLICY_RETRY` |

### Environment variables

| Variable | Value | Description |
|---|---|---|
| `PUBSUB_TOPIC` | `firestore-cdc-events` | Target Pub/Sub topic name |
| `GCP_PROJECT` | `sand-480914` | Project ID for Pub/Sub client |

### Build configuration

| Parameter | Value |
|---|---|
| **Build SA** | `firestore-cdc-function-sa@sand-480914.iam.gserviceaccount.com` |
| **Source** | `./cloud-function/` directory (zipped automatically) |
| **Artifact Registry** | Auto-created in `us-central1` |

---

## 7. Monitoring & Observability

### Function logs

```bash
# All logs for a specific function
gcloud functions logs read cdc-products-handler \
  --gen2 --region=us-central1 --limit=50

# Filter by severity
gcloud functions logs read cdc-products-handler \
  --gen2 --region=us-central1 --limit=50 \
  --filter="severity>=ERROR"

# Logs for all 3 functions
for col in products variants skus; do
  echo "=== cdc-${col}-handler ==="
  gcloud functions logs read "cdc-${col}-handler" \
    --gen2 --region=us-central1 --limit=10
done
```

### Cloud Run logs (more detail)

```bash
gcloud logging read \
  "resource.type=cloud_run_revision AND resource.labels.service_name=cdc-products-handler" \
  --project=sand-480914 --limit=30 \
  --format="table(timestamp, severity, textPayload)"
```

### Eventarc trigger status

```bash
# List all triggers
gcloud eventarc triggers list --location=nam5 --project=sand-480914

# Describe a specific trigger
gcloud eventarc triggers describe cdc-products-handler \
  --location=nam5 --project=sand-480914
```

### Pub/Sub metrics

```bash
# Check undelivered messages (backlog)
gcloud pubsub subscriptions describe firestore-cdc-events-sub \
  --project=sand-480914 \
  --format="value(numUndeliveredMessages)"

# Pull and inspect messages (for debugging)
gcloud pubsub subscriptions pull firestore-cdc-events-sub \
  --auto-ack --limit=10 --project=sand-480914
```

### Cloud Run service health

```bash
# List services
gcloud run services list --region=us-central1 --project=sand-480914

# Describe a service
gcloud run services describe cdc-products-handler \
  --region=us-central1 --project=sand-480914 \
  --format="yaml(status.conditions)"
```

### Key metrics to watch (Cloud Console)

| Metric | Location | What to Watch |
|---|---|---|
| Function invocation count | Cloud Functions > Metrics | Matches Firestore write rate |
| Function execution time | Cloud Functions > Metrics | Should be < 5s normally |
| Function error rate | Cloud Functions > Metrics | Should be 0% |
| Instance count | Cloud Run > Metrics | Stays within max (10) |
| Pub/Sub unacked messages | Pub/Sub > Subscription | Should be near 0 |
| Eventarc delivery latency | Eventarc > Triggers | End-to-end event delivery time |

### Logs Explorer queries

Open [Logs Explorer](https://console.cloud.google.com/logs?project=sand-480914) and use:

```
# All CDC function logs
resource.type="cloud_run_revision"
resource.labels.service_name=~"cdc-.*-handler"

# Errors only
resource.type="cloud_run_revision"
resource.labels.service_name=~"cdc-.*-handler"
severity>=ERROR

# Specific collection
resource.type="cloud_run_revision"
resource.labels.service_name="cdc-products-handler"
textPayload=~"Published CDC event"

# Failed Pub/Sub publishes
resource.type="cloud_run_revision"
resource.labels.service_name=~"cdc-.*-handler"
textPayload=~"Error|Exception|Traceback"
```

---

## 8. Alerting Configuration

### Recommended alerts (set up in Cloud Console > Monitoring > Alerting)

#### 1. Function error rate > 1%

```
Metric: cloudfunctions.googleapis.com/function/execution_count
Filter: status != "ok"
Threshold: > 1% of total invocations
Window: 5 minutes
Notification: Email to udayabalugudavalli@gmail.com
```

#### 2. Function execution time > 30s

```
Metric: cloudfunctions.googleapis.com/function/execution_times
Threshold: 99th percentile > 30,000 ms
Window: 5 minutes
```

#### 3. Pub/Sub subscription backlog > 1000 messages

```
Metric: pubsub.googleapis.com/subscription/num_undelivered_messages
Filter: subscription_id = "firestore-cdc-events-sub"
Threshold: > 1000
Window: 5 minutes
```

#### 4. Cloud Run instance count at max

```
Metric: run.googleapis.com/container/instance_count
Filter: service_name =~ "cdc-.*-handler"
Threshold: >= 10 (max instances)
Window: 5 minutes
```

---

## 9. Scaling & Performance

### Current limits

| Parameter | Value | Adjustable? |
|---|---|---|
| Max instances per function | 10 | Yes — `--max-instances` |
| Min instances | 0 | Yes — `--min-instances` (cost implication) |
| Timeout | 60s | Yes — up to 3600s |
| Memory | 256 MiB | Yes — up to 32 GiB |
| Concurrency | 1 | Yes — up to 1000 |
| Pub/Sub message retention | 7 days | Yes — up to 31 days |

### Adjusting limits

```bash
# Increase max instances for high-traffic collection
gcloud functions deploy cdc-products-handler \
  --gen2 --region=us-central1 \
  --max-instances=50 \
  --memory=512Mi \
  --timeout=120s \
  --quiet

# Set min instances to avoid cold starts
gcloud functions deploy cdc-products-handler \
  --gen2 --region=us-central1 \
  --min-instances=1 \
  --quiet
```

### Performance considerations

| Scenario | Recommendation |
|---|---|
| Burst writes (100+ docs/sec) | Increase `--max-instances` to 50+ |
| Cold start latency matters | Set `--min-instances=1` (adds cost) |
| Large documents (> 100 fields) | Increase `--memory` to 512Mi or 1Gi |
| Pub/Sub publish timeout | Increase `--timeout` to 120s |
| Firestore batch writes | Events arrive individually per document, not per batch |

### Throughput estimates

| Component | Throughput Limit |
|---|---|
| Firestore change stream | Near real-time, < 1s latency |
| Eventarc delivery | ~1000 events/sec per trigger |
| Cloud Run Function | ~10 concurrent requests (with max 10 instances) |
| Pub/Sub publish | ~10,000 messages/sec per topic |

---

## 10. CI/CD Pipeline Integration

### GitHub Actions example

```yaml
name: Deploy CDC Functions
on:
  push:
    branches: [main]
    paths: ['cloud-function/**']

jobs:
  deploy:
    runs-on: ubuntu-latest
    permissions:
      contents: read
      id-token: write

    steps:
      - uses: actions/checkout@v4

      - uses: google-github-actions/auth@v2
        with:
          workload_identity_provider: 'projects/514691775054/locations/global/workloadIdentityPools/POOL/providers/PROVIDER'
          service_account: 'firestore-cdc-function-sa@sand-480914.iam.gserviceaccount.com'

      - uses: google-github-actions/setup-gcloud@v2

      - name: Deploy functions
        run: |
          for col in products variants skus; do
            gcloud functions deploy "cdc-${col}-handler" \
              --gen2 --runtime=python312 --region=us-central1 \
              --source=./cloud-function --entry-point=on_firestore_change \
              --build-service-account="projects/sand-480914/serviceAccounts/firestore-cdc-function-sa@sand-480914.iam.gserviceaccount.com" \
              --quiet
          done
```

### Cloud Build example

```yaml
# cloudbuild.yaml
steps:
  - name: 'gcr.io/google.com/cloudsdktool/cloud-sdk'
    entrypoint: bash
    args:
      - '-c'
      - |
        for col in products variants skus; do
          gcloud functions deploy "cdc-$${col}-handler" \
            --gen2 --runtime=python312 --region=us-central1 \
            --source=./cloud-function --entry-point=on_firestore_change \
            --build-service-account="projects/${PROJECT_ID}/serviceAccounts/firestore-cdc-function-sa@${PROJECT_ID}.iam.gserviceaccount.com" \
            --quiet
        done
```

---

## 11. Disaster Recovery & Rollback

### Rollback a function to a previous revision

```bash
# List revisions
gcloud run revisions list \
  --service=cdc-products-handler \
  --region=us-central1

# Route traffic back to a previous revision
gcloud run services update-traffic cdc-products-handler \
  --region=us-central1 \
  --to-revisions=cdc-products-handler-REVISION=100
```

### Recreate from scratch

If the entire pipeline needs to be rebuilt:

```bash
# Tear down
./scripts/teardown.sh

# Wait 60s for deletions to propagate
sleep 60

# Redeploy
./scripts/setup.sh
```

### Pub/Sub message durability

- Unacknowledged messages are retained for **7 days** (configured)
- If functions are down, messages queue in the Pub/Sub subscription
- On function recovery, messages are automatically redelivered
- Eventarc uses **RETRY_POLICY_RETRY** — failed deliveries are retried

### Data recovery

- Firestore supports [point-in-time recovery](https://cloud.google.com/firestore/docs/pitr)
- Pub/Sub dead letter topics can capture permanently failed messages
- Cloud Logging retains function logs for 30 days by default

---

## 12. Cost Management

### Free tier coverage (monthly)

| Service | Free Tier | POC Usage | Within Free Tier? |
|---|---|---|---|
| Cloud Functions | 2M invocations, 400K GB-sec | < 1000 invocations | Yes |
| Cloud Run | 2M requests, 360K vCPU-sec | < 1000 requests | Yes |
| Pub/Sub | 10 GiB messages | < 1 MiB | Yes |
| Firestore | 1 GiB storage, 50K reads/day | < 100 reads/day | Yes |
| Eventarc | Free (billed via Pub/Sub) | — | Yes |
| Cloud Build | 120 build-min/day | < 5 min/deploy | Yes |
| Cloud Logging | 50 GiB/month | < 100 MiB | Yes |

**Estimated POC cost: $0/month** (within free tier).

### Cost optimization for production

| Strategy | Savings |
|---|---|
| Set `--min-instances=0` | Avoid idle instance charges |
| Use `--max-instances` cap | Prevent runaway scaling |
| Set Pub/Sub message retention to 1 day | Reduce storage costs |
| Use Pub/Sub filtering on subscriptions | Reduce consumer processing |
| Delete unused subscriptions | Avoid backlog storage charges |

### Monitor costs

```bash
# Check billing for the project
gcloud billing projects describe sand-480914
```

Or visit: [Billing Dashboard](https://console.cloud.google.com/billing/01C6A4-1F278B-30A0A1/reports?project=sand-480914)

---

## 13. Security Checklist

| # | Check | Status |
|---|---|---|
| 1 | Custom service accounts used (not default Compute Engine SA) | Done |
| 2 | Separate SAs for runtime and trigger (least privilege separation) | Done |
| 3 | No SA keys exported (uses GCP-managed credentials) | Done |
| 4 | Functions not publicly accessible (invoked only via Eventarc) | Done |
| 5 | Pub/Sub topic not publicly accessible | Done |
| 6 | IAM bindings are at project level (scope down for prod) | POC only |
| 7 | No secrets in environment variables | Done |
| 8 | Cloud Logging enabled for audit trail | Done |
| 9 | Retry policy enabled for at-least-once delivery | Done |
| 10 | Source code stored in version control | Done |

---

## 14. Operational Runbook

### Routine checks (daily/weekly)

```bash
# 1. Verify all functions are healthy
gcloud run services list --region=us-central1 --project=sand-480914

# 2. Check for errors in last 24h
gcloud logging read \
  "resource.type=cloud_run_revision AND severity>=ERROR AND timestamp>=\"$(date -u -v-24H '+%Y-%m-%dT%H:%M:%SZ')\"" \
  --project=sand-480914 --limit=50 \
  --format="table(timestamp, resource.labels.service_name, textPayload)"

# 3. Check Pub/Sub backlog
gcloud pubsub subscriptions describe firestore-cdc-events-sub \
  --format="value(numUndeliveredMessages)"

# 4. Verify triggers are active
gcloud eventarc triggers list --location=nam5 --project=sand-480914
```

### Incident: Events not flowing

```bash
# Step 1: Check function logs for errors
gcloud functions logs read cdc-products-handler \
  --gen2 --region=us-central1 --limit=20

# Step 2: Check Eventarc trigger status
gcloud eventarc triggers list --location=nam5

# Step 3: Check Cloud Run service status
gcloud run services describe cdc-products-handler \
  --region=us-central1 --format="yaml(status.conditions)"

# Step 4: Check IAM bindings still exist
gcloud projects get-iam-policy sand-480914 \
  --flatten="bindings[].members" \
  --filter="bindings.members:firestore-cdc" \
  --format="table(bindings.role, bindings.members)"

# Step 5: Manually trigger a test write via Firebase Console
# Then check logs again after 30 seconds
```

### Incident: High latency

```bash
# Check function execution times
gcloud logging read \
  "resource.type=cloud_run_revision AND resource.labels.service_name=cdc-products-handler" \
  --project=sand-480914 --limit=20 \
  --format="table(timestamp, httpRequest.latency)"

# Check instance count (might be at max)
gcloud run services describe cdc-products-handler \
  --region=us-central1 --format="yaml(status)"

# Scale up if needed
gcloud functions deploy cdc-products-handler \
  --gen2 --region=us-central1 \
  --max-instances=50 --quiet
```

### Incident: Pub/Sub backlog growing

```bash
# Check backlog size
gcloud pubsub subscriptions describe firestore-cdc-events-sub \
  --format="value(numUndeliveredMessages)"

# If consumer is down, check the subscriber application
# If messages are failing, check dead letter configuration

# Purge old messages (use with caution)
gcloud pubsub subscriptions seek firestore-cdc-events-sub --time=$(date -u '+%Y-%m-%dT%H:%M:%SZ')
```

---

## 15. Resource Cleanup

### Full teardown

```bash
./scripts/teardown.sh
```

### Selective cleanup

```bash
# Delete a single function
gcloud functions delete cdc-products-handler --gen2 --region=us-central1 --quiet

# Delete Pub/Sub subscription only
gcloud pubsub subscriptions delete firestore-cdc-events-sub --quiet

# Remove a single IAM binding
gcloud projects remove-iam-policy-binding sand-480914 \
  --member="serviceAccount:firestore-cdc-function-sa@sand-480914.iam.gserviceaccount.com" \
  --role="roles/pubsub.publisher"
```

### Verify cleanup

```bash
# Confirm no functions remain
gcloud functions list --gen2 --region=us-central1 --project=sand-480914

# Confirm no triggers remain
gcloud eventarc triggers list --location=nam5 --project=sand-480914

# Confirm service accounts deleted
gcloud iam service-accounts list --project=sand-480914 \
  --filter="email:firestore-cdc"
```
