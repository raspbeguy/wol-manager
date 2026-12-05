#!/usr/bin/ucode
// Wake-on-LAN HTTP API, run by uhttpd as CGI.
//
//   GET  /cgi-bin/wol/lists
//   POST /cgi-bin/wol/lists/<list>/wake
//   POST /cgi-bin/wol/lists/<list>/hosts/<host>/wake
//
// Authentication: "Authorization: Bearer <token>".
//
// Each request writes one line or more to the system log: one line for each
// host that it wakes, or else one line for the request.

'use strict';

import * as wm from 'wol_manager';

const STATUS = {
	'200': 'OK',
	'401': 'Unauthorized',
	'404': 'Not Found',
	'405': 'Method Not Allowed',
	'500': 'Internal Server Error',
	'503': 'Service Unavailable'
};

const client = getenv('REMOTE_ADDR');
const method = getenv('REQUEST_METHOD');
const path = getenv('PATH_INFO');

// The user of the request, when it is known. It goes into the syslog lines.
let user = null;

function reply(status, body, headers) {
	print(`Status: ${status} ${STATUS[status]}\r\n`);

	for (let k, v in headers ?? {})
		print(`${k}: ${v}\r\n`);

	print('Content-Type: application/json\r\n');
	print('Cache-Control: no-store\r\n\r\n');
	printf('%J\n', body);
	exit(0);
}

// Write the syslog line of a request that wakes no host. `reason` tells the
// administrator why the request failed. It can say more than the response.
function log_request(status, reason) {
	const fields = { client, user: user?.id, method, path, status };

	if (reason)
		fields.error = reason;

	wm.log(reason ? 'warning' : 'info', fields);
}

function deny(status, error, reason, headers) {
	log_request(status, reason);
	reply(status, { error }, headers);
}

function require_method(allowed) {
	if (method != allowed)
		deny(405, 'method not allowed', 'method_not_allowed', { Allow: allowed });
}

function list_view(cfg, id) {
	const list = cfg.lists[id];

	return {
		id,
		name: list.name,
		hosts: map(list.hosts, (h) => ({ id: h, name: cfg.hosts[h].name, mac: cfg.hosts[h].mac }))
	};
}

const cfg = wm.load();

if (!cfg.enabled)
	deny(503, 'service disabled', 'service_disabled');

const auth = wm.authenticate(cfg, getenv('HTTP_AUTHORIZATION'));

// A disabled user gets the same 401 as an unknown token, but the syslog line
// names this user.
user = auth.user;

if (auth.error)
	deny(401, 'invalid or missing token', auth.error,
		{ 'WWW-Authenticate': 'Bearer realm="wol-manager"' });

const parts = filter(split(path ?? '', '/'), (p) => p != '');
const n = length(parts);

if (n == 1 && parts[0] == 'lists') {
	require_method('GET');
	log_request(200);
	reply(200, { user: user.id, lists: map(user.allow, (id) => list_view(cfg, id)) });
}

const is_wake_list = (n == 3 && parts[0] == 'lists' && parts[2] == 'wake');
const is_wake_host = (n == 5 && parts[0] == 'lists' && parts[2] == 'hosts' && parts[4] == 'wake');

if (!is_wake_list && !is_wake_host)
	deny(404, 'unknown endpoint', 'unknown_endpoint');

require_method('POST');

const list_id = parts[1];
const host_id = is_wake_host ? parts[3] : null;

// A list that the user cannot wake gets the same answer as a list that does
// not exist, so that a token does not show the lists of other users. allow
// holds only lists that exist.
if (!(list_id in user.allow))
	deny(404, 'unknown list', 'unknown_list');

const hosts = wm.targets(cfg, list_id, host_id);

if (!hosts)
	deny(404, 'host not in this list', 'host_not_in_list');

// A list with no valid host wakes nothing: then the request line is the only
// trace of the request.
if (!length(hosts))
	log_request(200);

const results = map(hosts, (h) => wm.wake(h, { client, user: user.id, list: list_id }));
const failed = length(filter(results, (r) => !r.ok));

reply(failed ? 500 : 200, { list: list_id, results });
