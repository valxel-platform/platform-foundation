# The cluster and the file share gained a count (var.mode); these keep existing state where it was.
moved {
  from = google_container_cluster.plane
  to   = google_container_cluster.plane[0]
}
moved {
  from = google_container_node_pool.system
  to   = google_container_node_pool.system[0]
}
moved {
  from = google_container_node_pool.sandbox
  to   = google_container_node_pool.sandbox[0]
}
moved {
  from = google_filestore_instance.artifacts
  to   = google_filestore_instance.artifacts[0]
}
