module main

import json
import net.http
import net.urllib
import os
import strconv
import src.vacuum_model

struct LabHandler {
	public_dir string
}

fn parse_query(url string) map[string]string {
	mut result := map[string]string{}
	if !url.contains('?') {
		return result
	}
	for part in url.all_after('?').split('&') {
		if part == '' {
			continue
		}
		key := urllib.query_unescape(part.all_before('=')) or { continue }
		value := urllib.query_unescape(part.all_after('=')) or { continue }
		result[key] = value
	}
	return result
}

fn query_int(values map[string]string, key string, fallback int) int {
	raw := values[key] or { return fallback }
	return strconv.atoi(raw) or { fallback }
}

fn query_float(values map[string]string, key string, fallback f64) f64 {
	raw := values[key] or { return fallback }
	return strconv.atof64(raw) or { fallback }
}

fn parameters_from_url(url string) vacuum_model.Parameters {
	defaults := vacuum_model.default_parameters()
	values := parse_query(url)
	return vacuum_model.Parameters{
		duration_minutes:            query_int(values, 'duration_minutes', defaults.duration_minutes)
		write_tps:                   query_float(values, 'write_tps', defaults.write_tps)
		update_percent:              query_float(values, 'update_percent', defaults.update_percent)
		row_kb:                      query_float(values, 'row_kb', defaults.row_kb)
		vacuum_tuples_per_second:    query_float(values, 'vacuum_tuples_per_second', defaults.vacuum_tuples_per_second)
		report_start_minute:         query_int(values, 'report_start_minute', defaults.report_start_minute)
		snapshot_minutes:            query_int(values, 'snapshot_minutes', defaults.snapshot_minutes)
		transaction_timeout_minutes: query_int(values, 'transaction_timeout_minutes',
			defaults.transaction_timeout_minutes)
		baseline_table_gb:           query_float(values, 'baseline_table_gb', defaults.baseline_table_gb)
		buffer_cache_gb:             query_float(values, 'buffer_cache_gb', defaults.buffer_cache_gb)
		base_read_p99_ms:            query_float(values, 'base_read_p99_ms', defaults.base_read_p99_ms)
	}
}

fn response(status http.Status, content_type string, body string, allow string) http.Response {
	mut header := http.new_header(key: .content_type, value: content_type)
	header.add(.cache_control, 'no-store')
	header.add_custom('X-Content-Type-Options', 'nosniff') or {}
	header.add_custom('X-Frame-Options', 'DENY') or {}
	header.add_custom('Referrer-Policy', 'no-referrer') or {}
	header.add_custom('Content-Security-Policy', "default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; connect-src 'self'; base-uri 'none'; frame-ancestors 'none'; form-action 'none'") or {}
	if allow != '' {
		header.add_custom('Allow', allow) or {}
	}
	return http.new_response(
		status: status
		header: header
		body:   body
	)
}

fn mime_type(path string) string {
	return match os.file_ext(path).to_lower() {
		'.html' { 'text/html; charset=utf-8' }
		'.css' { 'text/css; charset=utf-8' }
		'.js' { 'text/javascript; charset=utf-8' }
		'.svg' { 'image/svg+xml' }
		else { 'application/octet-stream' }
	}
}

fn (mut handler LabHandler) handle(req http.Request) http.Response {
	if req.method != .get {
		return response(.method_not_allowed, 'text/plain; charset=utf-8', 'method not allowed',
			'GET')
	}
	path := req.url.all_before('?')
	if path == '/health' {
		return response(.ok, 'text/plain; charset=utf-8', 'ok', '')
	}
	if path == '/api/simulate' {
		simulation := vacuum_model.simulate(parameters_from_url(req.url))
		return response(.ok, 'application/json; charset=utf-8', json.encode(simulation),
			'')
	}

	relative_path := if path == '/' { 'index.html' } else { path.trim_left('/') }
	if relative_path.contains('..') || relative_path.contains('\\') {
		return response(.not_found, 'text/plain; charset=utf-8', 'not found', '')
	}
	file_path := os.join_path(handler.public_dir, relative_path)
	if !os.is_file(file_path) {
		return response(.not_found, 'text/plain; charset=utf-8', 'not found', '')
	}
	body := os.read_file(file_path) or {
		return response(.internal_server_error, 'text/plain; charset=utf-8', 'internal error',
			'')
	}
	return response(.ok, mime_type(file_path), body, '')
}

fn selected_port() int {
	mut port := os.getenv_opt('PORT') or { '8080' }.int()
	for index := 0; index < os.args.len - 1; index++ {
		if os.args[index] == '--port' {
			port = strconv.atoi(os.args[index + 1]) or { port }
		}
	}
	if port < 1024 || port > 65535 {
		return 8080
	}
	return port
}

fn has_argument(name string) bool {
	return name in os.args
}

fn print_default_json() {
	println(json.encode_pretty(vacuum_model.simulate(vacuum_model.default_parameters())))
}

fn healthcheck() {
	result := http.get('http://127.0.0.1:${selected_port()}/health') or { exit(1) }
	if result.status_code != 200 || result.body.trim_space() != 'ok' {
		exit(1)
	}
}

fn run_server() {
	executable_dir := os.dir(os.executable())
	public_dir := os.norm_path(os.join_path(executable_dir, '..', 'public'))
	mut server := http.Server{
		addr:    '0.0.0.0:${selected_port()}'
		handler: LabHandler{
			public_dir: public_dir
		}
	}
	server.listen_and_serve()
}

fn main() {
	if has_argument('--json') {
		print_default_json()
	} else if has_argument('--healthcheck') {
		healthcheck()
	} else {
		run_server()
	}
}
