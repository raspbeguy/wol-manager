// Shared logic for wol-manager: configuration, token authentication and
// Wake-on-LAN. Used by the CGI endpoint, the CLI tool and the rpcd plugin.

'use strict';

import { cursor } from 'uci';
import { readfile } from 'fs';
import { sha256 } from 'digest';

const CONFIG = 'wol_manager';
const ETHERWAKE = '/usr/bin/etherwake';
const URANDOM = '/dev/urandom';
const TOKEN_BYTES = 32;
const LOG_VALUE_MAX = 128;

const RE_ID = /^[A-Za-z0-9_]+$/;
const RE_MAC = /^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$/;
const RE_IFACE = /^[A-Za-z0-9_.-]{1,15}$/;
const RE_TOKEN = /^[0-9a-f]{64}$/;

// The words that config_get_bool of OpenWrt reads as true and as false.
const BOOL_TRUE = [ '1', 'on', 'true', 'yes', 'enabled' ];
const BOOL_FALSE = [ '0', 'off', 'false', 'no', 'disabled' ];

// Read a UCI boolean. An option that is not set gives `dflt`. Any other value
// gives false and an entry in `errors`: an `enabled` option that cannot be read
// must not leave the API or a user enabled.
function to_bool(v, dflt, errors, where) {
	if (v == null)
		return dflt;

	if (v in BOOL_TRUE)
		return true;

	if (!(v in BOOL_FALSE))
		push(errors, `${where}: invalid value '${v}' for enabled`);

	return false;
}

function to_list(v) {
	if (type(v) == 'array')
		return v;

	return (v != null) ? [ v ] : [];
}

function is_id(s) {
	return type(s) == 'string' && match(s, RE_ID) != null;
}

// Read the configuration. Invalid hosts, dangling references and entries
// given twice are left out of the result and reported in `errors`.
function load() {
	const uci = cursor();
	const globals = uci.get_all(CONFIG, 'globals') ?? {};
	const errors = [];
	const cfg = {
		enabled: to_bool(globals.enabled, true, errors, "globals 'globals'"),
		iface: globals.iface ?? 'br-lan',
		hosts: {},
		lists: {},
		users: {},
		errors
	};

	uci.foreach(CONFIG, 'host', (s) => {
		const id = s['.name'];
		const iface = s.iface ?? cfg.iface;

		if (type(s.mac) != 'string' || !match(s.mac, RE_MAC))
			push(cfg.errors, `host '${id}': invalid MAC address '${s.mac ?? ''}'`);
		else if (!match(iface, RE_IFACE))
			push(cfg.errors, `host '${id}': invalid interface '${iface}'`);
		else
			cfg.hosts[id] = { id, name: s.name ?? id, mac: uc(s.mac), iface };
	});

	uci.foreach(CONFIG, 'hostlist', (s) => {
		const id = s['.name'];
		const hosts = [];

		for (let h in to_list(s.host)) {
			if (h in hosts)
				push(cfg.errors, `hostlist '${id}': host '${h}' is given twice`);
			else if (cfg.hosts[h])
				push(hosts, h);
			else
				push(cfg.errors, `hostlist '${id}': unknown or invalid host '${h}'`);
		}

		cfg.lists[id] = { id, name: s.name ?? id, hosts };
	});

	uci.foreach(CONFIG, 'user', (s) => {
		const id = s['.name'];
		const allow = [];

		for (let l in to_list(s.allow)) {
			if (l in allow)
				push(cfg.errors, `user '${id}': hostlist '${l}' is given twice`);
			else if (cfg.lists[l])
				push(allow, l);
			else
				push(cfg.errors, `user '${id}': unknown hostlist '${l}'`);
		}

		cfg.users[id] = {
			id,
			enabled: to_bool(s.enabled, true, cfg.errors, `user '${id}'`),
			has_token: s.token_hash != null,
			token_hash: s.token_hash,
			allow
		};
	});

	return cfg;
}

function check() {
	return load().errors;
}

// Find the user of an Authorization header. Return { user } for an enabled
// user. Else return { error }, with the reason for the system log:
// missing_token, invalid_token, unknown_token or disabled_user. For
// disabled_user, `user` is also set.
function authenticate(cfg, header) {
	if (header == null || header == '')
		return { error: 'missing_token' };

	const m = match(header, /^bearer +([^ ]+)$/i);

	if (!m || !match(m[1], RE_TOKEN))
		return { error: 'invalid_token' };

	const hash = sha256(m[1]);
	let disabled = null;

	for (let id, u in cfg.users) {
		if (u.token_hash != hash)
			continue;

		if (u.enabled)
			return { user: u };

		disabled ??= u;
	}

	return disabled ? { error: 'disabled_user', user: disabled } : { error: 'unknown_token' };
}

// Return the hosts to wake: all hosts of the list, or only `host_id` if it
// is in the list. Return null if the list or the host is not found.
function targets(cfg, list_id, host_id) {
	const list = cfg.lists[list_id];

	if (!list)
		return null;

	if (host_id == null)
		return map(list.hosts, (h) => cfg.hosts[h]);

	return (host_id in list.hosts) ? [ cfg.hosts[host_id] ] : null;
}

// Make a value safe for one field of a syslog line. A space, a control
// character, a byte outside ASCII and `%` become %XX: a value cannot add a
// field or a line. An empty value becomes `-`. The result has 128 characters
// or less.
function log_value(v) {
	v = (v == null) ? '' : `${v}`;

	if (v == '')
		return '-';

	let s = '';

	for (let i = 0; i < length(v); i++) {
		const c = ord(v, i);
		const e = (c > 0x20 && c < 0x7f && c != 0x25) ? chr(c) : sprintf('%%%02X', c);

		if (length(s) + length(e) > LOG_VALUE_MAX)
			break;

		s += e;
	}

	return s;
}

// Write one line to the system log, with the tag `wol-manager` and the
// facility `user`. `fields` is an object: each key gives one `key=value`
// field, in the order of the object.
//
// If the line cannot be written, the line is lost and the caller goes on.
// system() throws if fork() or waitpid() fails, for example when the router
// has no free memory. The log must not stop a token change after its commit,
// or a response of the API.
function log(prio, fields) {
	const line = [];

	for (let k, v in fields)
		push(line, `${k}=${log_value(v)}`);

	try {
		system([ 'logger', '-t', 'wol-manager', '-p', `user.${prio}`, join(' ', line) ]);
	}
	catch (e) {
		// Nothing to do: there is no other place to report the error.
	}
}

// Send the magic packet. `who` is an object with the first fields of the
// syslog line: the caller and the list. Another value of `who` gives no
// field. Thus a script that gives a string, as for wol-manager 1.0.0, still
// wakes all its hosts.
function wake(host, who) {
	const rc = system([ ETHERWAKE, '-i', host.iface, host.mac ]);
	const ok = (rc == 0);
	const fields = (type(who) == 'object') ? { ...who } : {};

	fields.host = host.id;
	fields.mac = host.mac;
	fields.iface = host.iface;
	fields.result = ok ? 'ok' : 'error';

	if (!ok)
		fields.rc = rc;

	log(ok ? 'notice' : 'err', fields);

	return { host: host.id, mac: host.mac, ok };
}

// Write the changes of `uci` to the configuration. Throw if the write fails:
// the caller must not report, or log, a change that did not occur.
function commit(uci) {
	if (!uci.commit(CONFIG))
		die(`cannot write the configuration: ${uci.error() ?? 'unknown error'}`);
}

// Create a new token for an existing user. Only the SHA-256 hash is stored.
// Return the token in clear text, or null if the user does not exist. Throw
// if there are no random bytes, or if the configuration cannot be written:
// the user exists, and the caller must not say otherwise. The previous token
// stays valid in these cases.
function token_new(user_id) {
	const uci = cursor();

	if (!is_id(user_id) || uci.get(CONFIG, user_id) != 'user')
		return null;

	const raw = readfile(URANDOM, TOKEN_BYTES);

	if (raw == null || length(raw) != TOKEN_BYTES)
		die(`cannot read ${TOKEN_BYTES} random bytes from ${URANDOM}`);

	const token = hexenc(raw);

	uci.set(CONFIG, user_id, 'token_hash', sha256(token));
	commit(uci);
	log('notice', { token: 'new', user: user_id });

	return token;
}

// Remove the token of a user. Return false if the user does not exist. Throw
// if the configuration cannot be written: the token stays valid in that case.
function token_revoke(user_id) {
	const uci = cursor();

	if (!is_id(user_id) || uci.get(CONFIG, user_id) != 'user')
		return false;

	uci.delete(CONFIG, user_id, 'token_hash');
	commit(uci);
	log('notice', { token: 'revoked', user: user_id });

	return true;
}

export { is_id, load, check, authenticate, targets, log, wake, token_new, token_revoke };
