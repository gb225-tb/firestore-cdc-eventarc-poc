output "function_uris" {
  description = "URIs of the deployed Cloud Run Functions"
  value = {
    for name, fn in google_cloudfunctions2_function.cdc_handler :
    name => fn.service_config[0].uri
  }
}

output "pubsub_topic" {
  description = "Full resource name of the CDC Pub/Sub topic"
  value       = google_pubsub_topic.cdc_topic.id
}

output "pubsub_subscription" {
  description = "Full resource name of the test subscription"
  value       = google_pubsub_subscription.cdc_subscription.id
}

output "database_name" {
  description = "Firestore database name"
  value       = google_firestore_database.catalog.name
}

output "function_service_account" {
  description = "Email of the Cloud Run Function runtime service account"
  value       = google_service_account.function_runtime.email
}

output "eventarc_service_account" {
  description = "Email of the Eventarc trigger service account"
  value       = google_service_account.eventarc_trigger.email
}
