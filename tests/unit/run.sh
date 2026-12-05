#!/bin/sh
# CLI and CGI tests against the mocks in tests/mock: runs on any host with ucode.
set -eu
cd "$(dirname "$0")/../.."

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

mkdir "$T/lib"
cp tests/mock/uci.uc tests/mock/digest.uc "$T/lib/"
sed -e "s#'/usr/bin/etherwake'#'$PWD/tests/mock/bin/etherwake'#" -e "s#'/dev/urandom'#'$T/urandom'#" \
	files/wol_manager.uc > "$T/lib/wol_manager.uc"
echo "signal('SIGCHLD', 'ignore');" > "$T/lib/nochld.uc"
ln -s /dev/urandom "$T/urandom"
cp tests/unit/config.json "$T/config.json"

export MOCK_UCI="$T/config.json" MOCK_LOG="$T/calls.log"
PATH="$PWD/tests/mock/bin:$PATH"

fail=0

expect() {
	if [ "$2" = "$3" ]; then
		echo "ok   $1"
	else
		printf 'FAIL %s\n  expected: %s\n  got:      %s\n' "$1" "$2" "$3"
		fail=1
	fi
}

cli() { ucode -L "$T/lib" files/wol-manager.cli "$@"; }
# The CLI with a configuration that cannot be written (see tests/mock/uci.uc).
cli_ro() { MOCK_UCI_READONLY=1 ucode -L "$T/lib" files/wol-manager.cli "$@"; }
# The CLI and the CGI with SIGCHLD ignored (the preloaded module nochld), so
# that waitpid() fails and system() throws, as fork() does on a router with no
# free memory. Thus `logger` cannot run. Do not use them for a wake: etherwake
# also goes through system().
cli_nolog() { ucode -L "$T/lib" -l nochld files/wol-manager.cli "$@"; }
cgi_nolog() {
	env REQUEST_METHOD="$1" PATH_INFO="$2" HTTP_AUTHORIZATION="${3:+Bearer $3}" \
		ucode -L "$T/lib" -l nochld files/wol.cgi | tr -d '\r'
}
rc() { "$@" >/dev/null 2>&1 && echo 0 || echo $?; }

# Arguments: method, path, optional token.
cgi() {
	env REMOTE_ADDR=192.0.2.10 REQUEST_METHOD="$1" PATH_INFO="$2" HTTP_AUTHORIZATION="${3:+Bearer $3}" \
		ucode -L "$T/lib" files/wol.cgi | tr -d '\r'
}
# The syslog lines of the calls since the last `: > "$MOCK_LOG"`, without the
# tag and the priority.
logged() { sed -n 's/^logger -t wol-manager -p user\.[a-z]* //p' "$MOCK_LOG"; }
# The priority of the only syslog line.
prio() { sed -n 's/^logger -t wol-manager -p user\.\([a-z]*\) .*/\1/p' "$MOCK_LOG"; }
status() { cgi "$@" | sed -n '1s/^Status: \([0-9]*\).*/\1/p'; }

# Prints a ucode expression evaluated on the JSON body of the response, bound to `r`.
field() {
	expr=$1
	shift
	cgi "$@" | tail -n 1 | ucode -e "import { stdin } from 'fs'; let r = json(stdin.read('all')); print($expr, '\n');"
}

echo "--- configuration check"
expect "check lists every invalid entry" \
"host 'bad': invalid MAC address '02:00:00:00:00'
host 'badif': invalid interface 'br-lan; reboot'
hostlist 'bureau': host 'nas' is given twice
hostlist 'labo': unknown or invalid host 'ghost'
user 'alice': hostlist 'bureau' is given twice
user 'eve': unknown hostlist 'missing'
user 'hal': invalid value 'nope' for enabled" "$(cli check || true)"
expect "check exits 1 when the configuration has errors" 1 "$(rc cli check)"

echo "--- tokens"
ALICE=$(cli token alice 2>/dev/null)
BOB=$(cli token bob 2>/dev/null)
DAVE=$(cli token dave 2>/dev/null)
EVE=$(cli token eve 2>/dev/null)
FRED=$(cli token fred 2>/dev/null)
GUS=$(cli token gus 2>/dev/null)
HAL=$(cli token hal 2>/dev/null)
expect "a token is 64 lowercase hex digits" 1 "$(echo "$ALICE" | grep -cE '^[0-9a-f]{64}$')"
expect "two tokens differ" 1 "$([ "$ALICE" != "$BOB" ] && echo 1)"
expect "the clear token is not stored" 0 "$(grep -c "$ALICE" "$T/config.json" || true)"
expect "token for an unknown user fails" 1 "$(rc cli token nobody)"
expect "token for a section of another type fails" 1 "$(rc cli token nas)"
expect "token for an invalid section name fails" 1 "$(rc cli token 'a.b')"
rm "$T/urandom"
: > "$T/urandom"
expect "no random bytes: the CLI says so, not 'unknown user'" \
	"wol-manager: cannot read 32 random bytes from $T/urandom" "$(cli token alice 2>&1 >/dev/null)"
expect "no random bytes: the CLI exits 1" 1 "$(rc cli token alice)"
expect "no random bytes: the previous token stays valid" 200 "$(status GET /lists "$ALICE")"
rm "$T/urandom"
ln -s /dev/urandom "$T/urandom"

echo "--- authentication"
expect "no token: 401" 401 "$(status GET /lists)"
expect "unknown token: 401" 401 "$(status GET /lists 0000000000000000000000000000000000000000000000000000000000000000)"
expect "malformed token: 401" 401 "$(status GET /lists "x'; rm -rf /")"
expect "disabled user: 401" 401 "$(status GET /lists "$DAVE")"
expect "a user disabled with 'off' is disabled: 401" 401 "$(status GET /lists "$FRED")"
expect "a user enabled with 'yes' is enabled: 200" 200 "$(status GET /lists "$GUS")"
expect "a user whose enabled cannot be read is disabled: 401" 401 "$(status GET /lists "$HAL")"
expect "401 names the Bearer scheme" 1 "$(cgi GET /lists | grep -c '^WWW-Authenticate: Bearer')"
expect "the scheme is case-insensitive" 200 "$(env REQUEST_METHOD=GET PATH_INFO=/lists HTTP_AUTHORIZATION="bearer $ALICE" \
	ucode -L "$T/lib" files/wol.cgi | tr -d '\r' | sed -n '1s/^Status: \([0-9]*\).*/\1/p')"

echo "--- authorization"
expect "alice sees only her list, once although it is given twice" bureau "$(field "join(',', map(r.lists, (l) => l.id))" GET /lists "$ALICE")"
expect "hosts and MACs of the list, MAC in upper case, a host given twice once" "nas=AA:BB:CC:DD:EE:01,pc_alice=AA:BB:CC:DD:EE:02" \
	"$(field "join(',', map(r.lists[0].hosts, (h) => h.id + '=' + h.mac))" GET /lists "$ALICE")"
expect "invalid hosts are left out of a list" "nas,srv_labo" "$(field "join(',', map(r.lists[0].hosts, (h) => h.id))" GET /lists "$BOB")"
expect "a user whose only list is missing sees no list" 0 "$(field "length(r.lists)" GET /lists "$EVE")"
expect "unknown list: 404" 404 "$(status POST /lists/nope/wake "$ALICE")"
expect "a list of another user gets the same answer as a missing list" \
	"$(cgi POST /lists/nope/wake "$ALICE")" "$(cgi POST /lists/labo/wake "$ALICE")"
expect "the same for one host of a list of another user" \
	"$(cgi POST /lists/nope/hosts/nas/wake "$ALICE")" "$(cgi POST /lists/labo/hosts/nas/wake "$ALICE")"
expect "host not in the list: 404" 404 "$(status POST /lists/bureau/hosts/srv_labo/wake "$ALICE")"
expect "unknown endpoint: 404" 404 "$(status POST /lists/bureau "$ALICE")"
expect "GET on a wake endpoint: 405" 405 "$(status GET /lists/bureau/wake "$ALICE")"
expect "405 names the allowed method" 1 "$(cgi GET /lists/bureau/wake "$ALICE" | grep -c '^Allow: POST')"
expect "POST on /lists: 405" 405 "$(status POST /lists "$ALICE")"

echo "--- wake"
: > "$MOCK_LOG"
expect "wake a list: 200" 200 "$(status POST /lists/bureau/wake "$ALICE")"
expect "etherwake gets the interface and the MAC of each host, once" \
"etherwake -i br-lan AA:BB:CC:DD:EE:01
etherwake -i lan2 AA:BB:CC:DD:EE:02" "$(grep '^etherwake' "$MOCK_LOG")"
expect "each wake is logged with the client, the user and the list" \
"client=192.0.2.10 user=alice list=bureau host=nas mac=AA:BB:CC:DD:EE:01 iface=br-lan result=ok
client=192.0.2.10 user=alice list=bureau host=pc_alice mac=AA:BB:CC:DD:EE:02 iface=lan2 result=ok" "$(logged)"
expect "a wake that succeeds is a notice" "notice notice" "$(prio | tr '\n' ' ' | sed 's/ $//')"
: > "$MOCK_LOG"
expect "wake one host of a list" "pc_alice" "$(field "join(',', map(r.results, (x) => x.host))" POST /lists/bureau/hosts/pc_alice/wake "$ALICE")"
expect "only that host is woken" 1 "$(grep -c '^etherwake' "$MOCK_LOG")"
: > "$MOCK_LOG"
expect "a failed etherwake gives 500" 500 "$(status POST /lists/labo/wake "$BOB")"
expect "a failed wake is logged as an error, with the exit code of etherwake" \
	"user.err client=192.0.2.10 user=bob list=labo host=srv_labo mac=AA:BB:CC:DD:EE:03 iface=br-lan result=error rc=1" \
	"$(sed -n 's/^logger -t wol-manager -p //p' "$MOCK_LOG" | grep srv_labo)"
expect "the 500 body gives the result of each host" "nas=true,srv_labo=false" \
	"$(field "join(',', map(r.results, (x) => x.host + '=' + x.ok))" POST /lists/labo/wake "$BOB")"

echo "--- token lifecycle"
OLD=$ALICE
: > "$MOCK_LOG"
ALICE=$(cli token alice 2>/dev/null)
expect "a new token is logged, without the token" "token=new user=alice" "$(logged)"
expect "a new token replaces the old one" 401 "$(status GET /lists "$OLD")"
expect "the new token works" 200 "$(status GET /lists "$ALICE")"
: > "$MOCK_LOG"
cli revoke bob
expect "a revoke is logged" "token=revoked user=bob" "$(logged)"
expect "a revoked token is refused" 401 "$(status GET /lists "$BOB")"
expect "revoke of an unknown user fails" 1 "$(rc cli revoke nobody)"

echo "--- configuration that cannot be written"
: > "$MOCK_LOG"
expect "a new token that cannot be saved: the CLI says so" \
	"wol-manager: cannot write the configuration: I/O error" "$(cli_ro token alice 2>&1 >/dev/null)"
expect "a new token that cannot be saved: the CLI exits 1" 1 "$(rc cli_ro token alice)"
expect "a new token that cannot be saved: the previous token stays valid" 200 "$(status GET /lists "$ALICE")"
expect "a revoke that cannot be saved: the CLI says so" \
	"wol-manager: cannot write the configuration: I/O error" "$(cli_ro revoke alice 2>&1 >/dev/null)"
expect "a revoke that cannot be saved: the CLI exits 1" 1 "$(rc cli_ro revoke alice)"
expect "a revoke that cannot be saved: the token stays valid" 200 "$(status GET /lists "$ALICE")"
expect "a token change that cannot be saved writes no token line" 0 "$(grep -c ' token=' "$MOCK_LOG" || true)"

echo "--- system log that cannot be written"
OLD=$ALICE
expect "logger cannot run: it is the cause of the tests below" \
	"Runtime error: waitpid(): No child process" "$(ucode -L "$T/lib" -l nochld -e "system(['true']);" 2>&1 | head -n 1)"
ALICE=$(cli_nolog token alice 2>/dev/null) || true
expect "no log: the CLI still prints the new token" 1 "$(echo "$ALICE" | grep -cE '^[0-9a-f]{64}$')"
expect "no log: the new token replaces the old one" 401 "$(status GET /lists "$OLD")"
expect "no log: the new token works" 200 "$(status GET /lists "$ALICE")"
expect "no log: a revoke still succeeds" 0 "$(rc cli_nolog revoke fred)"
expect "no log: the revoked token is removed" "fred (disabled, token: none)" "$(cli show fred | head -n 1)"
expect "no log: a refused request still gets its status and its body" "$(cgi GET /lists)" "$(cgi_nolog GET /lists)"
expect "no log: a request that succeeds still gets its status and its body" \
	"$(cgi GET /lists "$ALICE")" "$(cgi_nolog GET /lists "$ALICE")"

echo "--- CLI"
expect "wake from the CLI exits 1 if a host fails" 1 "$(rc cli wake labo)"
: > "$MOCK_LOG"
expect "wake of one host from the CLI" 0 "$(rc cli wake bureau nas)"
expect "a wake from the CLI is logged without a client" \
	"user=admin-cli list=bureau host=nas mac=AA:BB:CC:DD:EE:01 iface=br-lan result=ok" "$(logged)"
: > "$MOCK_LOG"
expect "wake() with the string of 1.0.0, or with no caller, wakes all hosts" "true,true true" \
	"$(ucode -L "$T/lib" -e "import * as wm from 'wol_manager';
		const h = wm.targets(wm.load(), 'bureau');
		print(join(',', map(h, (x) => wm.wake(x, 'user=cron list=bureau').ok)), ' ', wm.wake(h[0]).ok, '\n');")"
expect "wake() without a caller object logs the fields of the host only" \
"host=nas mac=AA:BB:CC:DD:EE:01 iface=br-lan result=ok
host=pc_alice mac=AA:BB:CC:DD:EE:02 iface=lan2 result=ok
host=nas mac=AA:BB:CC:DD:EE:01 iface=br-lan result=ok" "$(logged)"
expect "wake of a host outside the list fails" 1 "$(rc cli wake bureau srv_labo)"
expect "show prints each user" "alice bob dave eve fred gus hal" "$(cli show | grep -v '^ ' | cut -d' ' -f1 | tr '\n' ' ' | sed 's/ $//')"
expect "show of an unknown user fails" 1 "$(rc cli show nobody)"
expect "no command prints the usage and fails" 1 "$(rc cli)"

echo "--- system log of the requests that wake no host"
# Arguments: expected line, method, path, optional token.
expect_line() {
	: > "$MOCK_LOG"
	cgi "$2" "$3" "${4:-}" >/dev/null
	expect "$2 $3 ${4:+(token)}: $1" "$1" "$(logged)"
}
expect_line "client=192.0.2.10 user=alice method=GET path=/lists status=200" GET /lists "$ALICE"
expect "a request that succeeds is info" info "$(prio)"
expect_line "client=192.0.2.10 user=- method=GET path=/lists status=401 error=missing_token" GET /lists
expect "a refused request is a warning" warning "$(prio)"
expect_line "client=192.0.2.10 user=- method=GET path=/lists status=401 error=invalid_token" GET /lists "x'; rm -rf /"
expect_line "client=192.0.2.10 user=- method=GET path=/lists status=401 error=unknown_token" \
	GET /lists 0000000000000000000000000000000000000000000000000000000000000000
expect_line "client=192.0.2.10 user=dave method=GET path=/lists status=401 error=disabled_user" GET /lists "$DAVE"
expect_line "client=192.0.2.10 user=alice method=POST path=/lists/bureau status=404 error=unknown_endpoint" \
	POST /lists/bureau "$ALICE"
expect_line "client=192.0.2.10 user=alice method=GET path=/lists/bureau/wake status=405 error=method_not_allowed" \
	GET /lists/bureau/wake "$ALICE"
expect_line "client=192.0.2.10 user=alice method=POST path=/lists/labo/wake status=404 error=unknown_list" \
	POST /lists/labo/wake "$ALICE"
expect_line "client=192.0.2.10 user=alice method=POST path=/lists/bureau/hosts/srv_labo/wake status=404 error=host_not_in_list" \
	POST /lists/bureau/hosts/srv_labo/wake "$ALICE"
expect_line "client=192.0.2.10 user=gus method=POST path=/lists/vide/wake status=200" POST /lists/vide/wake "$GUS"
: > "$MOCK_LOG"
env REQUEST_METHOD=GET PATH_INFO=/lists HTTP_AUTHORIZATION="Basic YWxpY2U6eA==" ucode -L "$T/lib" files/wol.cgi >/dev/null
expect "another scheme: invalid_token, and no client without REMOTE_ADDR" \
	"client=- user=- method=GET path=/lists status=401 error=invalid_token" "$(logged)"
: > "$MOCK_LOG"
cgi GET "$(printf '/lists/a b\nuser=root%%/\303\251')" "$ALICE" >/dev/null
expect "a space, a new line, % and a byte outside ASCII in the path become %XX" \
	"client=192.0.2.10 user=alice method=GET path=/lists/a%20b%0Auser=root%25/%C3%A9 status=404 error=unknown_endpoint" "$(logged)"
expect "a path cannot add a line" 1 "$(wc -l < "$MOCK_LOG" | tr -d ' ')"
: > "$MOCK_LOG"
cgi GET "/$(printf '%0300d' 0)" "$ALICE" >/dev/null
expect "a long path is cut to 128 characters" 128 "$(logged | sed 's/.* path=\([^ ]*\) .*/\1/' | tr -d '\n' | wc -c | tr -d ' ')"
: > "$MOCK_LOG"
cgi GET "/$(printf '%0126d' 0)é" "$ALICE" >/dev/null
expect "the cut does not split a %XX" "/$(printf '%0126d' 0)" "$(logged | sed 's/.* path=\([^ ]*\) .*/\1/')"
: > "$MOCK_LOG"
cgi GET /lists "$ALICE" >/dev/null
cgi POST /lists/bureau/wake "$ALICE" >/dev/null
cgi GET /lists/nope "$ALICE" >/dev/null
cgi GET /lists "$DAVE" >/dev/null
expect "the requests above wrote their lines" 5 "$(grep -c '^logger ' "$MOCK_LOG")"
expect "no syslog line gives a token" 0 "$(grep -c -e "$ALICE" -e "$DAVE" "$MOCK_LOG" || true)"

echo "--- global switch"
sed -i 's/"enabled": "1", "iface"/"enabled": "0", "iface"/' "$T/config.json"
: > "$MOCK_LOG"
expect "disabled API: 503" 503 "$(status GET /lists "$ALICE")"
expect "a request to the disabled API is logged before the token is read" \
	"client=192.0.2.10 user=- method=GET path=/lists status=503 error=service_disabled" "$(logged)"
sed -i 's/"enabled": "0", "iface"/"enabled": "no", "iface"/' "$T/config.json"
expect "API disabled with 'no': 503" 503 "$(status GET /lists "$ALICE")"
sed -i 's/"enabled": "no", "iface"/"enabled": "nope", "iface"/' "$T/config.json"
expect "API whose enabled cannot be read: 503" 503 "$(status GET /lists "$ALICE")"
expect "check reports the global enabled that cannot be read" 1 \
	"$(cli check | grep -c "^globals 'globals': invalid value 'nope' for enabled$")"

exit "$fail"
