# IAM Permissions — Firestore CDC via Eventarc & Cloud Run Functions

This document provides a complete reference of every service account, IAM role,
and permission required to deploy and operate the Firestore CDC pipeline.

---

## Project Details

| Parameter | Value |
|---|---|
| **Project ID** | `sand-480914` |
| **Project Number** | `514691775054` |
| **Owner** | `udayabalugudavalli@gmail.com` |
| **Billing Account** | `01C6A4-1F278B-30A0A1` |

---

## Table of Contents

1. [Architecture — Service Account Map](#1-architecture--service-account-map)
2. [Custom Service Accounts](#2-custom-service-accounts)
   - [Cloud Run Function Runtime SA](#21-cloud-run-function-runtime-sa)
   - [Eventarc Trigger SA](#22-eventarc-trigger-sa)
3. [Google-Managed Service Agents](#3-google-managed-service-agents)
   - [Eventarc Service Agent](#31-eventarc-service-agent)
   - [Pub/Sub Service Agent](#32-pubsub-service-agent)
   - [Cloud Build Service Agent](#33-cloud-build-service-agent)
   - [Compute Engine Default SA](#34-compute-engine-default-sa)
4. [User Account Permissions](#4-user-account-permissions)
5. [Complete IAM Bindings Summary](#5-complete-iam-bindings-summary)
6. [gcloud Commands — Full Reference](#6-gcloud-commands--full-reference)
7. [Least-Privilege Recommendations for Production](#7-least-privilege-recommendations-for-production)
8. [Troubleshooting IAM Issues](#8-troubleshooting-iam-issues)

---

## 1. Architecture — Service Account Map

```
Firestore ──(change stream)──▶ Eventarc ──(invoke)──▶ Cloud Run Function ──(publish)──▶ Pub/Sub
                                  │                          │
                                  │                          │
                          ┌───────┴────────┐         ┌───────┴────────┐
                          │  Eventarc      │         │  Function      │
                          │  Trigger SA    │         │  Runtime SA    │
                          │                │         │                │
                          │ eventarc.      │         │ pubsub.        │
                          │  eventReceiver │         │  publisher     │
                          │ run.invoker    │         │ logging.       │
                          │                │         │  logWriter     │
                          └────────────────┘         │ artifactregistry│
                                                     │  .writer       │
                          ┌────────────────┐         │ storage.       │
                          │  Pub/Sub       │         │  objectAdmin   │
                          │  Service Agent │         └────────────────┘
                          │                │
                          │ iam.service    │
                          │  AccountToken  │
                          │  Creator       │
                          └────────────────┘
```

---

## 2. Custom Service Accounts

These are service accounts explicitly created by the setup script or Terraform.

### 2.1 Cloud Run Function Runtime SA

This is the identity under which the 3 Cloud Run Functions execute at runtime.
It is also used as the **build service account** (because the default Compute Engine SA
is not available on this project).

| Field | Value |
|---|---|
| **Account ID** | `firestore-cdc-function-sa` |
| **Email** | `firestore-cdc-function-sa@sand-480914.iam.gserviceaccount.com` |
| **Purpose** | Runtime identity for all 3 Cloud Run Functions + build identity |
| **Used by** | `cdc-products-handler`, `cdc-variants-handler`, `cdc-skus-handler` |

#### Required IAM Roles

| # | Role | Resource | Reason |
|---|---|---|---|
| 1 | `roles/pubsub.publisher` | Project | Publish CDC messages to `firestore-cdc-events` topic |
| 2 | `roles/logging.logWriter` | Project | Write structured logs to Cloud Logging |
| 3 | `roles/artifactregistry.writer` | Project | Push container images during Cloud Build (build SA) |
| 4 | `roles/storage.objectAdmin` | Project | Read/write function source in GCS bucket (build SA) |

**Why build roles on the runtime SA?**
On new GCP projects (especially personal Gmail accounts), the default Compute Engine
service account (`PROJECT_NUMBER-compute@developer.gserviceaccount.com`) may not exist.
The `--build-service-account` flag in `gcloud functions deploy` uses the function runtime
SA for builds instead, which requires the Artifact Registry and Storage roles.

#### Permissions Included in Each Role

<details>
<summary>roles/pubsub.publisher</summary>

- `pubsub.topics.publish`
- `pubsub.topics.get`
</details>

<details>
<summary>roles/logging.logWriter</summary>

- `logging.logEntries.create`
</details>

<details>
<summary>roles/artifactregistry.writer</summary>

- `artifactregistry.repositories.uploadArtifacts`
- `artifactregistry.repositories.downloadArtifacts`
- `artifactregistry.tags.create`
- `artifactregistry.tags.update`
</details>

<details>
<summary>roles/storage.objectAdmin</summary>

- `storage.objects.create`
- `storage.objects.delete`
- `storage.objects.get`
- `storage.objects.list`
- `storage.objects.update`
</details>

---

### 2.2 Eventarc Trigger SA

This is the identity used by Eventarc triggers to deliver events to Cloud Run.

| Field | Value |
|---|---|
| **Account ID** | `firestore-cdc-eventarc-sa` |
| **Email** | `firestore-cdc-eventarc-sa@sand-480914.iam.gserviceaccount.com` |
| **Purpose** | Identity for all 3 Eventarc triggers to receive events and invoke Cloud Run |
| **Used by** | Eventarc triggers for `products`, `variants`, `skus` |

#### Required IAM Roles

| # | Role | Resource | Reason |
|---|---|---|---|
| 5 | `roles/eventarc.eventReceiver` | Project | Receive Firestore change events via Eventarc |
| 6 | `roles/run.invoker` | Project | Invoke the Cloud Run service backing each function |

#### Permissions Included in Each Role

<details>
<summary>roles/eventarc.eventReceiver</summary>

- `eventarc.events.receiveAuditLogWritten`
- `eventarc.events.receiveEvent`
</details>

<details>
<summary>roles/run.invoker</summary>

- `run.routes.invoke`
</details>

---

## 3. Google-Managed Service Agents

These accounts are auto-created by GCP when the corresponding API is enabled.
You **do not** create them, but some require explicit IAM grants.

### 3.1 Eventarc Service Agent

| Field | Value |
|---|---|
| **Email** | `service-514691775054@gcp-sa-eventarc.iam.gserviceaccount.com` |
| **Auto-granted Role** | `roles/eventarc.serviceAgent` |
| **Manual Action** | None required |

Manages Eventarc trigger infrastructure: creates Pub/Sub topics and subscriptions
for event delivery, configures push endpoints to Cloud Run. The `serviceAgent` role
is automatically granted when the Eventarc API is enabled.

### 3.2 Pub/Sub Service Agent

| Field | Value |
|---|---|
| **Email** | `service-514691775054@gcp-sa-pubsub.iam.gserviceaccount.com` |
| **Auto-granted Role** | `roles/pubsub.serviceAgent` |
| **Manual Action** | **YES — requires explicit grant** |

#### Additional Manual Grant Required

| # | Role | Resource | Reason |
|---|---|---|---|
| 7 | `roles/iam.serviceAccountTokenCreator` | Project | Mint OIDC tokens so Pub/Sub push subscriptions can authenticate to Cloud Run on behalf of the Eventarc trigger SA |

> **Critical:** Without this binding, Eventarc event delivery to Cloud Run fails
> with `403 Forbidden`. Pub/Sub cannot generate identity tokens to authenticate
> the push request to the Cloud Run endpoint.

### 3.3 Cloud Build Service Agent

| Field | Value |
|---|---|
| **Email** | `service-514691775054@cloudbuild.gserviceaccount.com` |
| **Auto-granted Role** | `roles/cloudbuild.serviceAgent` |
| **Manual Action** | None required |

Used during `gcloud functions deploy` to build the container image for the function.
Automatically has permissions to:
- Build container images
- Push images to Artifact Registry
- Read source code from Cloud Storage

### 3.4 Compute Engine Default SA

| Field | Value |
|---|---|
| **Email** | `514691775054-compute@developer.gserviceaccount.com` |
| **Status** | **Not used in this project** |

The default Compute Engine service account. On this project, it does not exist
(common on new personal Gmail projects). We bypass it entirely by using the
function runtime SA as the build service account via `--build-service-account`.

---

## 4. User Account Permissions

The human operator (`udayabalugudavalli@gmail.com`) running the setup scripts
or Terraform needs the following permissions:

### If you have `roles/owner` (recommended for POC)

`roles/owner` includes all permissions below. Since this is a personal Gmail
project, you are the Owner by default. **No additional grants needed.**

### If using least-privilege (for production / enterprise)

| Role | Reason |
|---|---|
| `roles/iam.serviceAccountAdmin` | Create and manage custom service accounts |
| `roles/iam.serviceAccountUser` | Act as service accounts during function deployment |
| `roles/resourcemanager.projectIamAdmin` | Add/remove IAM policy bindings |
| `roles/cloudfunctions.admin` | Deploy and manage Cloud Functions |
| `roles/run.admin` | Manage Cloud Run services (backing 2nd-gen functions) |
| `roles/eventarc.admin` | Create and manage Eventarc triggers |
| `roles/pubsub.admin` | Create and manage Pub/Sub topics and subscriptions |
| `roles/datastore.owner` | Create and manage Firestore databases |
| `roles/serviceusage.serviceUsageAdmin` | Enable GCP APIs |
| `roles/storage.admin` | Create GCS buckets for function source code |

---

## 5. Complete IAM Bindings Summary

All 7 IAM bindings required for the pipeline:

| # | Member (Service Account) | Role | Scope | Applied By |
|---|---|---|---|---|
| 1 | `firestore-cdc-function-sa@sand-480914.iam.gserviceaccount.com` | `roles/pubsub.publisher` | Project | setup.sh / Terraform |
| 2 | `firestore-cdc-function-sa@sand-480914.iam.gserviceaccount.com` | `roles/logging.logWriter` | Project | setup.sh / Terraform |
| 3 | `firestore-cdc-function-sa@sand-480914.iam.gserviceaccount.com` | `roles/artifactregistry.writer` | Project | setup.sh / Terraform |
| 4 | `firestore-cdc-function-sa@sand-480914.iam.gserviceaccount.com` | `roles/storage.objectAdmin` | Project | setup.sh / Terraform |
| 5 | `firestore-cdc-eventarc-sa@sand-480914.iam.gserviceaccount.com` | `roles/eventarc.eventReceiver` | Project | setup.sh / Terraform |
| 6 | `firestore-cdc-eventarc-sa@sand-480914.iam.gserviceaccount.com` | `roles/run.invoker` | Project | setup.sh / Terraform |
| 7 | `service-514691775054@gcp-sa-pubsub.iam.gserviceaccount.com` | `roles/iam.serviceAccountTokenCreator` | Project | setup.sh / Terraform |

---

## 6. gcloud Commands — Full Reference

### Get Project Number

```bash
PROJECT_NUMBER=$(gcloud projects describe sand-480914 --format='value(projectNumber)')
echo $PROJECT_NUMBER
# Output: 514691775054
```

### Create Custom Service Accounts

```bash
gcloud iam service-accounts create firestore-cdc-function-sa \
  --display-name="Firestore CDC Cloud Run Function Runtime SA" \
  --project=sand-480914

gcloud iam service-accounts create firestore-cdc-eventarc-sa \
  --display-name="Firestore CDC Eventarc Trigger SA" \
  --project=sand-480914
```

### Grant Roles — Function Runtime SA (bindings 1–4)

```bash
# 1. Pub/Sub publisher
gcloud projects add-iam-policy-binding sand-480914 \
  --member="serviceAccount:firestore-cdc-function-sa@sand-480914.iam.gserviceaccount.com" \
  --role="roles/pubsub.publisher" --condition=None

# 2. Log writer
gcloud projects add-iam-policy-binding sand-480914 \
  --member="serviceAccount:firestore-cdc-function-sa@sand-480914.iam.gserviceaccount.com" \
  --role="roles/logging.logWriter" --condition=None

# 3. Artifact Registry writer (for builds)
gcloud projects add-iam-policy-binding sand-480914 \
  --member="serviceAccount:firestore-cdc-function-sa@sand-480914.iam.gserviceaccount.com" \
  --role="roles/artifactregistry.writer" --condition=None

# 4. Storage object admin (for builds)
gcloud projects add-iam-policy-binding sand-480914 \
  --member="serviceAccount:firestore-cdc-function-sa@sand-480914.iam.gserviceaccount.com" \
  --role="roles/storage.objectAdmin" --condition=None
```

### Grant Roles — Eventarc Trigger SA (bindings 5–6)

```bash
# 5. Event receiver
gcloud projects add-iam-policy-binding sand-480914 \
  --member="serviceAccount:firestore-cdc-eventarc-sa@sand-480914.iam.gserviceaccount.com" \
  --role="roles/eventarc.eventReceiver" --condition=None

# 6. Cloud Run invoker
gcloud projects add-iam-policy-binding sand-480914 \
  --member="serviceAccount:firestore-cdc-eventarc-sa@sand-480914.iam.gserviceaccount.com" \
  --role="roles/run.invoker" --condition=None
```

### Grant Roles — Pub/Sub Service Agent (binding 7)

```bash
# 7. Token creator (critical for Eventarc → Cloud Run delivery)
gcloud projects add-iam-policy-binding sand-480914 \
  --member="serviceAccount:service-514691775054@gcp-sa-pubsub.iam.gserviceaccount.com" \
  --role="roles/iam.serviceAccountTokenCreator" --condition=None
```

### Verify All Bindings

```bash
# List all IAM bindings for the function SA
gcloud projects get-iam-policy sand-480914 \
  --flatten="bindings[].members" \
  --filter="bindings.members:firestore-cdc-function-sa" \
  --format="table(bindings.role)"

# List all IAM bindings for the eventarc SA
gcloud projects get-iam-policy sand-480914 \
  --flatten="bindings[].members" \
  --filter="bindings.members:firestore-cdc-eventarc-sa" \
  --format="table(bindings.role)"
```

---

## 7. Least-Privilege Recommendations for Production

The current POC uses project-level bindings for simplicity. For production:

| Current (POC) | Production Recommendation |
|---|---|
| `roles/pubsub.publisher` at project level | Bind to specific topic: `roles/pubsub.publisher` on `projects/PROJECT/topics/firestore-cdc-events` |
| `roles/run.invoker` at project level | Bind to specific Cloud Run services only |
| `roles/storage.objectAdmin` at project level | Scope to the function source bucket only |
| `roles/artifactregistry.writer` at project level | Scope to the specific Artifact Registry repository |
| Single SA for all 3 functions | Create per-collection SAs if isolation is needed |

---

## 8. Troubleshooting IAM Issues

### "Permission 'pubsub.topics.publish' denied"

**Cause:** Function runtime SA missing `roles/pubsub.publisher`.
**Fix:** Apply binding #1.

### "403 Forbidden" on Cloud Run invocation from Eventarc

**Cause:** One of two issues:
1. Eventarc trigger SA missing `roles/run.invoker` → Apply binding #6.
2. Pub/Sub service agent missing `roles/iam.serviceAccountTokenCreator` → Apply binding #7.

### Eventarc trigger shows "FAILED" or events not delivered

**Cause:** Multiple possible issues. Check in order:
1. Eventarc trigger SA has `roles/eventarc.eventReceiver` (binding #5)
2. Eventarc trigger SA has `roles/run.invoker` (binding #6)
3. Pub/Sub service agent has `roles/iam.serviceAccountTokenCreator` (binding #7)

```bash
# Check trigger status
gcloud eventarc triggers list --location=nam5 --project=sand-480914
```

### "Service account not found" during function deployment

**Cause:** Default Compute Engine SA doesn't exist.
**Fix:** Use `--build-service-account` flag (already configured in `setup.sh`).

### "Unable to act as service account" during deployment

**Cause:** Deploying user needs `roles/iam.serviceAccountUser`.
**Fix:** For personal projects, ensure you're authenticated as the Owner:
```bash
gcloud auth login udayabalugudavalli@gmail.com
```

### Firestore events not arriving at all

1. Confirm database is in **Native mode** (not Datastore mode)
2. Confirm Eventarc trigger location matches Firestore location (`nam5`)
3. Wait up to **10 minutes** — new triggers need time to start receiving events
4. Verify triggers exist:
   ```bash
   gcloud eventarc triggers list --location=nam5 --project=sand-480914
   ```
5. Check Cloud Run logs for silent errors:
   ```bash
   gcloud logging read \
     "resource.type=cloud_run_revision AND resource.labels.service_name=cdc-products-handler" \
     --project=sand-480914 --limit=20 \
     --format="table(timestamp, severity, textPayload)"
   ```
