variable "project_id" {
  description = "GCP project ID"
  type        = string
}

variable "region" {
  description = "GCP region for Cloud Run and Cloud Functions"
  type        = string
  default     = "us-central1"
}

variable "firestore_location" {
  description = "Firestore database location (multi-region: nam5, eur3; or single-region)"
  type        = string
  default     = "nam5"
}

variable "database_name" {
  description = "Firestore database name"
  type        = string
  default     = "(default)"
}

variable "pubsub_topic_name" {
  description = "Name of the Pub/Sub topic for CDC events"
  type        = string
  default     = "firestore-cdc-events"
}

variable "collections" {
  description = "Firestore collections to watch for changes"
  type        = list(string)
  default     = ["products", "variants", "skus"]
}
