#!/bin/bash
set -euo pipefail

# ── Configuration (must match setup-mongodb-compat.sh) ───────────────────────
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

echo "══════════════════════════════════════════════════════════════"
echo "  Tearing down Firestore (MongoDB Compatible) CDC resources"
echo "══════════════════════════════════════════════════════════════"
echo ""

gcloud config set project "${PROJECT_ID}"

echo "[1/6] Deleting Cloud Run Functions..."
for COLLECTION in "${COLLECTIONS[@]}"; do
  FUNCTION_NAME="cdc-mongo-${COLLECTION}-handler"
  echo "  Deleting ${FUNCTION_NAME}..."
  gcloud functions delete "${FUNCTION_NAME}" \
    --gen2 --region="${REGION}" --quiet \
    2>/dev/null || echo "  ↳ ${FUNCTION_NAME} not found — skipping."
done

echo "[2/6] Deleting Eventarc triggers (if any remain)..."
for COLLECTION in "${COLLECTIONS[@]}"; do
  TRIGGER_NAME="cdc-mongo-${COLLECTION}-handler"
  gcloud eventarc triggers delete "${TRIGGER_NAME}" \
    --location="${FIRESTORE_LOCATION}" --quiet \
    2>/dev/null || true
done

echo "[3/6] Deleting Pub/Sub subscription and topic..."
gcloud pubsub subscriptions delete "${PUBSUB_TOPIC}-sub" --quiet \
  2>/dev/null || echo "  ↳ Subscription not found — skipping."
gcloud pubsub topics delete "${PUBSUB_TOPIC}" --quiet \
  2>/dev/null || echo "  ↳ Topic not found — skipping."

echo "[4/6] Removing IAM bindings..."
PROJECT_NUMBER=$(gcloud projects describe "${PROJECT_ID}" --format='value(projectNumber)')

gcloud projects remove-iam-policy-binding "${PROJECT_ID}" \
  --member="serviceAccount:${FUNCTION_SA_EMAIL}" \
  --role="roles/pubsub.publisher" --quiet 2>/dev/null || true
gcloud projects remove-iam-policy-binding "${PROJECT_ID}" \
  --member="serviceAccount:${FUNCTION_SA_EMAIL}" \
  --role="roles/logging.logWriter" --quiet 2>/dev/null || true
gcloud projects remove-iam-policy-binding "${PROJECT_ID}" \
  --member="serviceAccount:${FUNCTION_SA_EMAIL}" \
  --role="roles/artifactregistry.writer" --quiet 2>/dev/null || true
gcloud projects remove-iam-policy-binding "${PROJECT_ID}" \
  --member="serviceAccount:${FUNCTION_SA_EMAIL}" \
  --role="roles/storage.objectAdmin" --quiet 2>/dev/null || true
gcloud projects remove-iam-policy-binding "${PROJECT_ID}" \
  --member="serviceAccount:${EVENTARC_SA_EMAIL}" \
  --role="roles/eventarc.eventReceiver" --quiet 2>/dev/null || true
gcloud projects remove-iam-policy-binding "${PROJECT_ID}" \
  --member="serviceAccount:${EVENTARC_SA_EMAIL}" \
  --role="roles/run.invoker" --quiet 2>/dev/null || true

echo "[5/6] Deleting service accounts..."
gcloud iam service-accounts delete "${FUNCTION_SA_EMAIL}" --quiet \
  2>/dev/null || echo "  ↳ Function SA not found — skipping."
gcloud iam service-accounts delete "${EVENTARC_SA_EMAIL}" --quiet \
  2>/dev/null || echo "  ↳ Eventarc SA not found — skipping."

echo "[6/6] Deleting Cloud Storage source bucket..."
gsutil -m rm -r "gs://${PROJECT_ID}-cdc-function-source" \
  2>/dev/null || echo "  ↳ Bucket not found — skipping."

echo ""
echo "Teardown complete."
echo ""
echo "Note: Firestore database '${DATABASE_NAME}' was NOT deleted (to avoid data loss)."
echo "      To delete it manually:"
echo "        gcloud firestore databases delete --database='${DATABASE_NAME}'"
echo ""
