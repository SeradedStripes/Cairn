module dev

import db

// Store is an in-memory store for local UI development.
// It is not persistent and is only meant for CAIRN_DEV_UI mode.
pub struct Store {}

pub fn new_store() Store {
	return Store{}
}

pub fn (s Store) app_summaries() ![]db.AppSummary {
	return []db.AppSummary{}
}

pub fn (s Store) app_by_uid(_uid string) !db.App {
	return error('app not found')
}

pub fn (s Store) app_by_name(_name string) !db.App {
	return error('app not found')
}

pub fn (s Store) services(_app_uid string) ![]db.Service {
	return []db.Service{}
}

pub fn (s Store) all_services() ![]db.Service {
	return []db.Service{}
}

pub fn (s Store) service_by_uid(_uid string) !db.Service {
	return error('service not found')
}

pub fn (s Store) deployments(_app_uid string) ![]db.Deployment {
	return []db.Deployment{}
}

pub fn (s Store) recent_deployments(_limit int) ![]db.DeploymentSummary {
	return []db.DeploymentSummary{}
}

pub fn (s Store) get_setting(_key string) !string {
	return ''
}

pub fn (s Store) network_totals_for_scopes(_scopes []string, _since i64) ![]db.NetworkTotals {
	return []db.NetworkTotals{}
}

pub fn (s Store) network_series_for_scopes(_scopes []string, _since i64, _bucket_seconds i64) ![]db.NetworkSeriesPoint {
	return []db.NetworkSeriesPoint{}
}

pub fn (s Store) network_recent_for_scopes(_scopes []string, _since i64) ![]db.NetworkSample {
	return []db.NetworkSample{}
}

pub fn (s Store) network_first_ts(_scope string) !i64 {
	return 0
}

pub fn (s Store) network_scopes_with_prefix(_prefix string) ![]string {
	return []string{}
}

pub fn (s Store) api_tokens() ![]db.ApiToken {
	return []db.ApiToken{}
}

pub fn (s Store) api_token_by_hash(_token_hash string) !db.ApiToken {
	return error('token not found')
}

pub fn (s Store) resource_series_for_scopes(_scopes []string, _since i64, _bucket_seconds i64) ![]db.ResourceSeriesPoint {
	return []db.ResourceSeriesPoint{}
}

pub fn (s Store) disk_series_for_scopes(_scopes []string, _since i64, _bucket_seconds i64) ![]db.DiskSeriesPoint {
	return []db.DiskSeriesPoint{}
}

pub fn (s Store) resource_first_ts() !i64 {
	return 0
}

pub fn (s Store) disk_first_ts() !i64 {
	return 0
}

pub fn (s Store) traefik_entrypoints() ![]db.TraefikEntrypoint {
	return []db.TraefikEntrypoint{}
}

pub fn (mut s Store) create_app_with_services(_name string, _description string, _compose string, _services []db.NewService) !string {
	return error('dev UI store is read-only')
}

pub fn (mut s Store) update_app(_uid string, _name string, _description string, _compose string) ! {
	return error('dev UI store is read-only')
}

pub fn (mut s Store) update_app_env(_uid string, _env string) ! {
	return error('dev UI store is read-only')
}

pub fn (s Store) onion_identities() ![]db.OnionIdentity {
	return []db.OnionIdentity{}
}

pub fn (mut s Store) ensure_onion_identity(_uid string) !db.OnionIdentity {
	return error('dev UI store is read-only')
}

pub fn (mut s Store) update_service_settings(_uid string, _image string, _rolling bool, _http_host string, _http_port int, _tcp_routes string, _udp_routes string, _https_enabled bool, _tor_enabled bool, _tor_port int) ! {
	return error('dev UI store is read-only')
}

pub fn (mut s Store) set_service_desired_state(_uid string, _desired_state string) ! {
	return error('dev UI store is read-only')
}

pub fn (mut s Store) set_setting(_key string, _value string) ! {
	return error('dev UI store is read-only')
}

pub fn (mut s Store) upsert_traefik_entrypoint(_name string, _address string) ! {
	return error('dev UI store is read-only')
}

pub fn (mut s Store) delete_traefik_entrypoint(_name string) ! {
	return error('dev UI store is read-only')
}

pub fn (mut s Store) create_service(_app_uid string, _name string, _image string, _rolling bool) !string {
	return error('dev UI store is read-only')
}

pub fn (mut s Store) create_deployment(_app_uid string, _service_uid string, _image string, _action db.DeploymentAction) !string {
	return error('dev UI store is read-only')
}

pub fn (mut s Store) create_api_token(_name string, _token_hash string, _permissions string) !string {
	return error('dev UI store is read-only')
}

pub fn (mut s Store) update_api_token_permissions(_uid string, _permissions string) ! {
	return error('dev UI store is read-only')
}

pub fn (mut s Store) delete_api_token(_uid string) ! {
	return error('dev UI store is read-only')
}

pub fn (mut s Store) admin_count() !int {
	return 1
}

pub fn (mut s Store) create_user(_team string, _username string, _password_hash string, _is_admin bool) !string {
	return error('dev UI store is read-only')
}

pub fn (mut s Store) user_by_uid(_uid string) !db.User {
	return error('user not found')
}

pub fn (mut s Store) user_by_username(_username string) !db.User {
	return error('user not found')
}

pub fn (mut s Store) create_session(_token_hash string, _user_uid string, _expires_at string) ! {}

pub fn (mut s Store) session_by_token_hash(_token_hash string) !db.Session {
	return error('session not found')
}

pub fn (mut s Store) delete_session(_token_hash string) ! {}

pub fn (mut s Store) delete_expired_sessions() ! {}
