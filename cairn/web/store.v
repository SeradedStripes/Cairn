module web

import db

// Store is the DB surface the dashboard needs.
pub interface Store {
	app_summaries() ![]db.AppSummary
	app_by_uid(uid string) !db.App
	app_by_name(name string) !db.App
	services(app_uid string) ![]db.Service
	all_services() ![]db.Service
	service_by_uid(uid string) !db.Service
	deployments(app_uid string) ![]db.Deployment
	recent_deployments(limit int) ![]db.DeploymentSummary
	get_setting(key string) !string
	network_totals_for_scopes(scopes []string, since i64) ![]db.NetworkTotals
	network_series_for_scopes(scopes []string, since i64, bucket_seconds i64) ![]db.NetworkSeriesPoint
	network_recent_for_scopes(scopes []string, since i64) ![]db.NetworkSample
	network_first_ts(scope string) !i64
	network_scopes_with_prefix(prefix string) ![]string
	api_tokens() ![]db.ApiToken
	api_token_by_hash(token_hash string) !db.ApiToken
	resource_series_for_scopes(scopes []string, since i64, bucket_seconds i64) ![]db.ResourceSeriesPoint
	disk_series_for_scopes(scopes []string, since i64, bucket_seconds i64) ![]db.DiskSeriesPoint
	resource_first_ts() !i64
	disk_first_ts() !i64
	traefik_entrypoints() ![]db.TraefikEntrypoint
	onion_identities() ![]db.OnionIdentity
mut:
	create_app_with_services(name string, description string, compose string, services []db.NewService) !string
	update_app(uid string, name string, description string, compose string) !
	update_app_env(uid string, env string) !
	update_service_settings(uid string, image string, rolling bool, http_host string, http_port int, tcp_routes string, udp_routes string, https_enabled bool, tor_enabled bool, tor_port int) !
	ensure_onion_identity(uid string) !db.OnionIdentity
	set_service_desired_state(uid string, desired_state string) !
	set_setting(key string, value string) !
	upsert_traefik_entrypoint(name string, address string) !
	delete_traefik_entrypoint(name string) !
	create_service(app_uid string, name string, image string, rolling bool) !string
	create_deployment(app_uid string, service_uid string, image string, action db.DeploymentAction) !string
	create_api_token(name string, token_hash string, permissions string) !string
	update_api_token_permissions(uid string, permissions string) !
	delete_api_token(uid string) !
}
