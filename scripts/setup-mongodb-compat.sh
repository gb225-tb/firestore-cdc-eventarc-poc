#!/bin/bash
set -euo pipefail

# ══════════════════════════════════════════════════════════════════════════════
#  Firestore with MongoDB Compatibility — CDC Pipeline Setup
#
#  This creates a Firestore Enterprise database with MongoDB-compatible API
#  access enabled. The CDC pipeline (Eventarc → Cloud Run → Pub/Sub) works
#  identically to the native Firestore setup — same event types, same
#  CloudEvent format, same function code.
#
#  The key difference: data can be read/written using MongoDB drivers and
#  mongosh (MongoDB shell) in addition to the Firestore API.
#
#  IMPORTANT: Enterprise edition has different pricing than standard Firestore.
#  See: https://cloud.google.com/firestore/pricing
# ══════════════════════════════════════════════════════════════════════════════

# ── Configuration ────────────────────────────────────────────────────────────
PROJECT_ID="sand-480914"
REGION="us-central1"
FIRESTORE_LOCATION="nam5"
DATABASE_NAME="tb-catalog-mongodb"
PUBSUB_TOPIC="firestore-mongodb-cdc-events"
COLLECTIONS=("products" "variants" "skus")
FUNCTION_SA_NAME="firestore-cdc-function-sa"
EVENTARC_SA_NAME="firestore-cdc-eventarc-sa"

FUNCTION_SA_EMAIL="${FUNCTION_SA_NAME}@${PROJECT_ID}.iam.gserviceaccount.com"
EVENTARC_SA_EMAIL="${EVENTARC_SA_NAME}@${PROJECT_ID}.iam.gserviceaccount.com"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "══════════════════════════════════════════════════════════════"
echo "  Firestore (MongoDB Compatible) CDC Pipeline Setup"
echo "══════════════════════════════════════════════════════════════"
echo ""
echo "  Database:    ${DATABASE_NAME} (Enterprise + MongoDB API)"
echo "  Location:    ${FIRESTORE_LOCATION}"
echo "  Collections: ${COLLECTIONS[*]}"
echo "  Pub/Sub:     ${PUBSUB_TOPIC}"
echo ""

# ── 1. Set project ──────────────────────────────────────────────────────────
echo "[1/8] Setting active project to ${PROJECT_ID}..."
gcloud config set project "${PROJECT_ID}"

# ── 2. Enable APIs ──────────────────────────────────────────────────────────
echo "[2/8] Enabling required APIs..."
gcloud services enable \
  compute.googleapis.com \
  firestore.googleapis.com \
  pubsub.googleapis.com \
  eventarc.googleapis.com \
  cloudfunctions.googleapis.com \
  run.googleapis.com \
  cloudbuild.googleapis.com \
  artifactregistry.googleapis.com

echo "  Waiting 30s for API propagation..."
sleep 30

# ── 3. Create Firestore database (Enterprise + MongoDB compatible) ───────────
echo "[3/8] Creating Firestore Enterprise database with MongoDB compatibility..."
echo "       Database name: ${DATABASE_NAME}"
echo "       Edition: Enterprise"
echo "       MongoDB-compatible API: Enabled"

gcloud firestore databases create \
  --database="${DATABASE_NAME}" \
  --location="${FIRESTORE_LOCATION}" \
  --edition=enterprise \
  --enable-mongodb-compatible-data-access \
  2>/dev/null && echo "  ✓ Database '${DATABASE_NAME}' created." \
  || echo "  ↳ Database '${DATABASE_NAME}' already exists — skipping."

# ── 4. Create Pub/Sub topic & subscription ───────────────────────────────────
echo "[4/8] Creating Pub/Sub topic and subscription..."
gcloud pubsub topics create "${PUBSUB_TOPIC}" \
  2>/dev/null || echo "  ↳ Topic already exists — skipping."

gcloud pubsub subscriptions create "${PUBSUB_TOPIC}-sub" \
  --topic="${PUBSUB_TOPIC}" \
  --ack-deadline=20 \
  --message-retention-duration=7d \
  2>/dev/null || echo "  ↳ Subscription already exists — skipping."

# ── 5. Create service accounts ──────────────────────────────────────────────
echo "[5/8] Creating service accounts..."
gcloud iam service-accounts create "${FUNCTION_SA_NAME}" \
  --display-name="Firestore CDC Cloud Run Function Runtime SA" \
  2>/dev/null || echo "  ↳ Function SA already exists — skipping."

gcloud iam service-accounts create "${EVENTARC_SA_NAME}" \
  --display-name="Firestore CDC Eventarc Trigger SA" \
  2>/dev/null || echo "  ↳ Eventarc SA already exists — skipping."

# ── 6. Grant IAM roles ──────────────────────────────────────────────────────
echo "[6/8] Granting IAM roles..."

PROJECT_NUMBER=$(gcloud projects describe "${PROJECT_ID}" --format='value(projectNumber)')

# Function runtime SA → Pub/Sub publisher
gcloud projects add-iam-policy-binding "${PROJECT_ID}" \
  --member="serviceAccount:${FUNCTION_SA_EMAIL}" \
  --role="roles/pubsub.publisher" \
  --condition=None --quiet

# Eventarc trigger SA → receive events
gcloud projects add-iam-policy-binding "${PROJECT_ID}" \
  --member="serviceAccount:${EVENTARC_SA_EMAIL}" \
  --role="roles/eventarc.eventReceiver" \
  --condition=None --quiet

# Eventarc trigger SA → invoke Cloud Run
gcloud projects add-iam-policy-binding "${PROJECT_ID}" \
  --member="serviceAccount:${EVENTARC_SA_EMAIL}" \
  --role="roles/run.invoker" \
  --condition=None --quiet

# Pub/Sub service agent → create OIDC tokens for push delivery
PUBSUB_SA="service-${PROJECT_NUMBER}@gcp-sa-pubsub.iam.gserviceaccount.com"
gcloud projects add-iam-policy-binding "${PROJECT_ID}" \
  --member="serviceAccount:${PUBSUB_SA}" \
  --role="roles/iam.serviceAccountTokenCreator" \
  --condition=None --quiet

# Function SA → build permissions (when default Compute Engine SA is absent)
gcloud projects add-iam-policy-binding "${PROJECT_ID}" \
  --member="serviceAccount:${FUNCTION_SA_EMAIL}" \
  --role="roles/logging.logWriter" \
  --condition=None --quiet

gcloud projects add-iam-policy-binding "${PROJECT_ID}" \
  --member="serviceAccount:${FUNCTION_SA_EMAIL}" \
  --role="roles/artifactregistry.writer" \
  --condition=None --quiet

gcloud projects add-iam-policy-binding "${PROJECT_ID}" \
  --member="serviceAccount:${FUNCTION_SA_EMAIL}" \
  --role="roles/storage.objectAdmin" \
  --condition=None --quiet

echo "  IAM bindings applied."

# ── 7. Deploy Cloud Run Functions (one per collection) ──────────────────────
echo "[7/8] Deploying Cloud Run Functions (one per collection)..."

for COLLECTION in "${COLLECTIONS[@]}"; do
  FUNCTION_NAME="cdc-mongo-${COLLECTION}-handler"
  echo ""
  echo "  Deploying ${FUNCTION_NAME} for collection '${COLLECTION}'..."

  gcloud functions deploy "${FUNCTION_NAME}" \
    --gen2 \
    --runtime=python312 \
    --region="${REGION}" \
    --source="${SCRIPT_DIR}/../cloud-function" \
    --entry-point=on_firestore_change \
    --trigger-location="${FIRESTORE_LOCATION}" \
    --trigger-event-filters="type=google.cloud.firestore.document.v1.written" \
    --trigger-event-filters="database=${DATABASE_NAME}" \
    --trigger-event-filters-path-pattern="document=${COLLECTION}/{docId}" \
    --run-service-account="${FUNCTION_SA_EMAIL}" \
    --trigger-service-account="${EVENTARC_SA_EMAIL}" \
    --build-service-account="projects/${PROJECT_ID}/serviceAccounts/${FUNCTION_SA_EMAIL}" \
    --set-env-vars="PUBSUB_TOPIC=${PUBSUB_TOPIC},GCP_PROJECT=${PROJECT_ID}" \
    --memory=256Mi \
    --timeout=60s \
    --max-instances=10 \
    --quiet

  echo "  ✓ ${FUNCTION_NAME} deployed."
done

# ── 8. Summary ──────────────────────────────────────────────────────────────
echo ""
echo "══════════════════════════════════════════════════════════════"
echo "  Setup complete!"
echo "══════════════════════════════════════════════════════════════"
echo ""
echo "  Project:        ${PROJECT_ID}"
echo "  Region:         ${REGION}"
echo "  Database:       ${DATABASE_NAME} (Enterprise + MongoDB API)"
echo "  Pub/Sub Topic:  ${PUBSUB_TOPIC}"
echo "  Function SA:    ${FUNCTION_SA_EMAIL}"
echo "  Eventarc SA:    ${EVENTARC_SA_EMAIL}"
echo ""
echo "  Functions deployed:"
for COLLECTION in "${COLLECTIONS[@]}"; do
  echo "    - cdc-mongo-${COLLECTION}-handler  →  ${COLLECTION}/{docId}"
done
echo ""
echo "  ── Connect with mongosh ──────────────────────────────────"
echo ""
echo "  1. Install mongosh: https://www.mongodb.com/docs/mongodb-shell/install/"
echo ""
echo "  2. Get connection string:"
echo "     gcloud firestore databases describe --database=${DATABASE_NAME} \\"
echo "       --format='value(mongoConfig.connectionString)'"
echo ""
echo "  3. Connect:"
echo "     mongosh \"\$(gcloud firestore databases describe --database=${DATABASE_NAME} \\"
echo "       --format='value(mongoConfig.connectionString)')\" \\"
echo "       --username \"\$(gcloud auth print-access-token)\" \\"
echo "       --password dummy \\"
echo "       --authMechanism PLAIN"
echo ""
echo "  ── Pull CDC messages ─────────────────────────────────────"
echo "  gcloud pubsub subscriptions pull ${PUBSUB_TOPIC}-sub --auto-ack --limit=10"
echo ""
