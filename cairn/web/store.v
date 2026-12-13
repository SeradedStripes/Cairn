module web

import db

// Store is the DB surface the dashboard needs.
pub interface Store {
	app_summaries() ![]db.AppSummary
	app_by_uid(uid string) !db.App
	services(app_uid string) ![]db.Service
	service_by_uid(uid string) !db.Service
	deployments(app_uid string) ![]db.Deployment
	recent_deployments(limit int) ![]db.DeploymentSummary
mut:
	create_app_with_services(name string, description string, compose string, services []db.NewService) !string
	create_service(app_uid string, name string, image string, rolling bool) !string
	create_deployment(app_uid string, service_uid string, image string) !string
}
