output "dataset" {
  description = "project.dataset, for the tool's cost source and for the console's export settings."
  value       = "${var.project}.${google_bigquery_dataset.billing.dataset_id}"
}
