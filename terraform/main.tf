# ─────────────────────────────────────────────────────────────────────────────
# Data sources
# ─────────────────────────────────────────────────────────────────────────────

data "google_project" "current" {
  project_id = var.project_id
}

# ─────────────────────────────────────────────────────────────────────────────
# Enable required APIs
# ─────────────────────────────────────────────────────────────────────────────

resource "google_project_service" "apis" {
  for_each = toset([
    "compute.googleapis.com",
    "firestore.googleapis.com",
    "pubsub.googleapis.com",
    "eventarc.googleapis.com",
    "cloudfunctions.googleapis.com",
    "run.googleapis.com",
    "cloudbuild.googleapis.com",
    "artifactregistry.googleapis.com",
  ])

  project            = var.project_id
  service            = each.key
  disable_on_destroy = false
}

# ─────────────────────────────────────────────────────────────────────────────
# Firestore database (Native mode) — named database
# ─────────────────────────────────────────────────────────────────────────────

resource "google_firestore_database" "catalog" {
  project     = var.project_id
  name        = var.database_name
  location_id = var.firestore_location
  type        = "FIRESTORE_NATIVE"

  depends_on = [google_project_service.apis]
}

# ─────────────────────────────────────────────────────────────────────────────
# Pub/Sub topic + test subscription
# ─────────────────────────────────────────────────────────────────────────────

resource "google_pubsub_topic" "cdc_topic" {
  project = var.project_id
  name    = var.pubsub_topic_name

  depends_on = [google_project_service.apis]
}

resource "google_pubsub_subscription" "cdc_subscription" {
  project = var.project_id
  name    = "${var.pubsub_topic_name}-sub"
  topic   = google_pubsub_topic.cdc_topic.id

  ack_deadline_seconds       = 20
  message_retention_duration = "604800s"
}

# ─────────────────────────────────────────────────────────────────────────────
# Service accounts
# ─────────────────────────────────────────────────────────────────────────────

resource "google_service_account" "function_runtime" {
  project      = var.project_id
  account_id   = "firestore-cdc-function-sa"
  display_name = "Firestore CDC Cloud Run Function Runtime SA"
}

resource "google_service_account" "eventarc_trigger" {
  project      = var.project_id
  account_id   = "firestore-cdc-eventarc-sa"
  display_name = "Firestore CDC Eventarc Trigger SA"
}

# ─────────────────────────────────────────────────────────────────────────────
# IAM bindings
# ─────────────────────────────────────────────────────────────────────────────

resource "google_project_iam_member" "function_pubsub_publisher" {
  project = var.project_id
  role    = "roles/pubsub.publisher"
  member  = "serviceAccount:${google_service_account.function_runtime.email}"
}

resource "google_project_iam_member" "function_log_writer" {
  project = var.project_id
  role    = "roles/logging.logWriter"
  member  = "serviceAccount:${google_service_account.function_runtime.email}"
}

resource "google_project_iam_member" "function_artifact_writer" {
  project = var.project_id
  role    = "roles/artifactregistry.writer"
  member  = "serviceAccount:${google_service_account.function_runtime.email}"
}

resource "google_project_iam_member" "function_storage_admin" {
  project = var.project_id
  role    = "roles/storage.objectAdmin"
  member  = "serviceAccount:${google_service_account.function_runtime.email}"
}

resource "google_project_iam_member" "eventarc_event_receiver" {
  project = var.project_id
  role    = "roles/eventarc.eventReceiver"
  member  = "serviceAccount:${google_service_account.eventarc_trigger.email}"
}

resource "google_project_iam_member" "eventarc_run_invoker" {
  project = var.project_id
  role    = "roles/run.invoker"
  member  = "serviceAccount:${google_service_account.eventarc_trigger.email}"
}

resource "google_project_iam_member" "pubsub_token_creator" {
  project = var.project_id
  role    = "roles/iam.serviceAccountTokenCreator"
  member  = "serviceAccount:service-${data.google_project.current.number}@gcp-sa-pubsub.iam.gserviceaccount.com"
}

# ─────────────────────────────────────────────────────────────────────────────
# Cloud Function source code → GCS
# ─────────────────────────────────────────────────────────────────────────────

resource "google_storage_bucket" "function_source" {
  project                     = var.project_id
  name                        = "${var.project_id}-cdc-function-source"
  location                    = var.region
  force_destroy               = true
  uniform_bucket_level_access = true
}

data "archive_file" "function_source" {
  type        = "zip"
  source_dir  = "${path.module}/../cloud-function"
  output_path = "${path.module}/.tmp/function-source.zip"
}

resource "google_storage_bucket_object" "function_source" {
  name   = "function-source-${data.archive_file.function_source.output_md5}.zip"
  bucket = google_storage_bucket.function_source.name
  source = data.archive_file.function_source.output_path
}

# ─────────────────────────────────────────────────────────────────────────────
# Cloud Run Functions — one per collection, all sharing the same source
# ─────────────────────────────────────────────────────────────────────────────

resource "google_cloudfunctions2_function" "cdc_handler" {
  for_each = toset(var.collections)

  project  = var.project_id
  name     = "cdc-${each.value}-handler"
  location = var.region

  build_config {
    runtime     = "python312"
    entry_point = "on_firestore_change"

    service_account = google_service_account.function_runtime.id

    source {
      storage_source {
        bucket = google_storage_bucket.function_source.name
        object = google_storage_bucket_object.function_source.name
      }
    }
  }

  service_config {
    max_instance_count    = 10
    min_instance_count    = 0
    available_memory      = "256M"
    timeout_seconds       = 60
    service_account_email = google_service_account.function_runtime.email

    environment_variables = {
      PUBSUB_TOPIC = var.pubsub_topic_name
      GCP_PROJECT  = var.project_id
    }
  }

  event_trigger {
    trigger_region        = var.firestore_location
    event_type            = "google.cloud.firestore.document.v1.written"
    retry_policy          = "RETRY_POLICY_RETRY"
    service_account_email = google_service_account.eventarc_trigger.email

    event_filters {
      attribute = "database"
      value     = var.database_name
    }

    event_filters {
      attribute = "document"
      value     = "${each.value}/{docId}"
      operator  = "match-path-pattern"
    }
  }

  depends_on = [
    google_project_service.apis,
    google_firestore_database.catalog,
    google_pubsub_topic.cdc_topic,
    google_project_iam_member.function_pubsub_publisher,
    google_project_iam_member.function_log_writer,
    google_project_iam_member.function_artifact_writer,
    google_project_iam_member.function_storage_admin,
    google_project_iam_member.eventarc_event_receiver,
    google_project_iam_member.eventarc_run_invoker,
    google_project_iam_member.pubsub_token_creator,
  ]
}
