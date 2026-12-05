output "folders" {
  description = "Folder IDs by name."
  value       = { for k, f in google_folder.folders : k => f.folder_id }
}

output "projects" {
  description = "Project IDs by role: security, tools, nonprod, prod, workspaces."
  value       = { for k, p in google_project.projects : k => p.project_id }
}

output "project_numbers" {
  value = { for k, p in google_project.projects : k => p.number }
}
