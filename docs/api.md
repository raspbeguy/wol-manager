# HTTP API

The API lets a user wake the hosts of the lists that the administrator allows for this user. It runs on the router as a CGI program of `uhttpd`.

This document describes the API of wol-manager 1.x. The paths, the status codes and the JSON fields are the public surface of the project. A change that breaks them needs a new major version (see [CHANGELOG.md](../CHANGELOG.md)).

## Overview

The base URL is `https://<router>/cgi-bin/wol`.

| Method | Path | Action |
|---|---|---|
| `GET` | `/cgi-bin/wol/lists` | Returns the lists of the user, with their hosts. |
| `POST` | `/cgi-bin/wol/lists/{list}/wake` | Wakes all hosts of the list. |
| `POST` | `/cgi-bin/wol/lists/{list}/hosts/{host}/wake` | Wakes one host of the list. |

The examples in this document use these variables:

```sh
ROUTER=https://router   # the address of the router
TOKEN=...               # given by the administrator
```

## Authentication

Each request must have this header:

```
Authorization: Bearer <token>
```

- The name of the scheme is not case-sensitive: `bearer` also works.
- A token is 64 lowercase hexadecimal digits. Any other value gets `401`.
- A disabled user gets `401`, also with a correct token.

The administrator creates a token on the router with `wol-manager token <user>`, or with the `Generate` button of the LuCI page. The router shows the token once and stores only its SHA-256 hash. A new token replaces the previous token of the user. To remove the token of a user, the administrator runs `wol-manager revoke <user>`.

## Requests and responses

- `{list}` and `{host}` are identifiers: letters, digits and `_` only. They are the section names in `/etc/config/wol_manager`, and the `Identifier` column of the LuCI page.
- The API reads no request body and no query string.
- Each response has the headers `Content-Type: application/json` and `Cache-Control: no-store`. The body is one JSON object.
- An error response has the body `{ "error": "<message>" }`.

### Order of the checks

The API does these checks in this order, and stops at the first check that fails:

1. If the API is disabled, the answer is `503`.
2. If the token is missing, invalid or unknown, or if the user is disabled, the answer is `401`.
3. If the path is not one of the three paths above, the answer is `404`.
4. If the method is not the method of the path, the answer is `405`.
5. If the list does not exist, or if the user cannot wake it, the answer is `404`.
6. If the host is not in the list, the answer is `404`.

Thus a request without a token to a disabled API gets `503`, not `401`. A `GET` on a wake path gets `405`, also for a list that does not exist.

## `GET /cgi-bin/wol/lists`

Returns the lists that the user can wake, with their hosts.

```sh
curl -H "Authorization: Bearer $TOKEN" "$ROUTER/cgi-bin/wol/lists"
```

Response `200`:

```json
{
  "user": "alice",
  "lists": [
    {
      "id": "office",
      "name": "Office",
      "hosts": [
        { "id": "nas", "name": "NAS", "mac": "AA:BB:CC:DD:EE:01" },
        { "id": "pc_alice", "name": "pc_alice", "mac": "AA:BB:CC:DD:EE:02" }
      ]
    },
    {
      "id": "lab",
      "name": "lab",
      "hosts": [
        { "id": "nas", "name": "NAS", "mac": "AA:BB:CC:DD:EE:01" },
        { "id": "printer", "name": "Printer", "mac": "AA:BB:CC:DD:EE:03" }
      ]
    }
  ]
}
```

| Field | Type | Description |
|---|---|---|
| `user` | string | The identifier of the user that owns the token. |
| `lists` | array | The lists that the user can wake, in the order of `list allow` in the configuration. |
| `lists[].id` | string | The identifier of the list. Use it in the wake paths. |
| `lists[].name` | string | The description of the list. If the list has no description, its identifier. |
| `lists[].hosts` | array | The hosts of the list, in the order of `list host` in the configuration. |
| `lists[].hosts[].id` | string | The identifier of the host. Use it in the path that wakes one host. |
| `lists[].hosts[].name` | string | The description of the host. If the host has no description, its identifier. |
| `lists[].hosts[].mac` | string | The MAC address of the host, in upper case, with colons. |

- A list or a host that the configuration gives twice is in the response once.
- A host with an invalid MAC address or interface is not in the response. `wol-manager check` reports it.
- A user with no list gets `"lists": []`.
- The response does not give the interface of a host.

## `POST /cgi-bin/wol/lists/{list}/wake`

Wakes all hosts of the list, in the order of the list.

```sh
curl -X POST -H "Authorization: Bearer $TOKEN" "$ROUTER/cgi-bin/wol/lists/office/wake"
```

Response `200`:

```json
{
  "list": "office",
  "results": [
    { "host": "nas", "mac": "AA:BB:CC:DD:EE:01", "ok": true },
    { "host": "pc_alice", "mac": "AA:BB:CC:DD:EE:02", "ok": true }
  ]
}
```

| Field | Type | Description |
|---|---|---|
| `list` | string | The identifier of the list. |
| `results` | array | One entry for each host of the list, in the order of the list. |
| `results[].host` | string | The identifier of the host. |
| `results[].mac` | string | The MAC address of the host, in upper case, with colons. |
| `results[].ok` | boolean | `true` if `etherwake` sent the magic packet, `false` if it failed. |

If `etherwake` fails for one host or more, the status is `500`, and the body has the same fields. The router still tries all other hosts of the list:

```json
{
  "list": "lab",
  "results": [
    { "host": "nas", "mac": "AA:BB:CC:DD:EE:01", "ok": true },
    { "host": "printer", "mac": "AA:BB:CC:DD:EE:03", "ok": false }
  ]
}
```

- `ok: true` means that the magic packet left the router. It does not mean that the host woke up: Wake-on-LAN gives no answer.
- A list with no valid host gets `200` with `"results": []`.

## `POST /cgi-bin/wol/lists/{list}/hosts/{host}/wake`

Wakes one host of the list. The host must be in the list.

```sh
curl -X POST -H "Authorization: Bearer $TOKEN" "$ROUTER/cgi-bin/wol/lists/office/hosts/nas/wake"
```

Response `200`:

```json
{
  "list": "office",
  "results": [
    { "host": "nas", "mac": "AA:BB:CC:DD:EE:01", "ok": true }
  ]
}
```

The fields are the same as for the wake of a list. If `etherwake` fails, the status is `500` and `ok` is `false`.

## Status codes

| Status | `error` | Cause | Other header |
|---|---|---|---|
| `200` | | The request succeeded. | |
| `401` | `invalid or missing token` | The token is missing, invalid or unknown, or the user is disabled. | `WWW-Authenticate: Bearer realm="wol-manager"` |
| `404` | `unknown endpoint` | The path is not one of the three paths of the API. | |
| `404` | `unknown list` | The list does not exist, or the user cannot wake it. | |
| `404` | `host not in this list` | The host does not exist, is not in the list, or is invalid. | |
| `405` | `method not allowed` | The method is not the method of the path. | `Allow: GET` or `Allow: POST` |
| `500` | | `etherwake` failed for one host or more. The body has `results`. | |
| `503` | `service disabled` | `globals.enabled` is false, or has an invalid value. | |

A list that the user cannot wake gets the same `404` as a list that does not exist. Thus a token does not show the lists of other users.

## System log

The API, the CLI and the token commands write lines to the system log of the router. Each line has the tag `wol-manager` and the facility `user`. To read the lines, run `logread -e wol-manager` on the router:

```
Sat Dec  5 10:12:01 2026 user.info wol-manager: client=10.50.30.2 user=alice method=GET path=/lists status=200
Sat Dec  5 10:12:04 2026 user.notice wol-manager: client=10.50.30.2 user=alice list=office host=nas mac=AA:BB:CC:DD:EE:01 iface=br-lan.1 result=ok
Sat Dec  5 10:12:09 2026 user.err wol-manager: client=10.50.30.2 user=alice list=lab host=printer mac=AA:BB:CC:DD:EE:03 iface=br-lan.1 result=error rc=1
Sat Dec  5 10:15:30 2026 user.warn wol-manager: client=203.0.113.7 user=- method=POST path=/lists/office/wake status=401 error=unknown_token
Sat Dec  5 10:20:00 2026 user.notice wol-manager: token=new user=bob
```

### Format

A line is a list of `key=value` fields, with one space between two fields.

- A value has no space. An unknown value is `-`.
- In a value, a space, a control character, a byte outside ASCII and `%` are written as `%XX` (hexadecimal). Thus a request cannot add a field or a line.
- A value has 128 characters or less. A longer value is cut.
- No line gives a token.
- If `logger` cannot run, for example when the router has no free memory, the line is lost. The request, the wake or the token change does not fail because of this.

### Lines of the API

Each request to the API writes one line or more:

- A request that wakes hosts writes one line for each host.
- Any other request writes one line. This includes a refused request, and the wake of a list with no valid host.

The line of a host that a request wakes has these fields:

| Field | Description |
|---|---|
| `client` | The IP address of the client, as `uhttpd` gives it (`REMOTE_ADDR`). |
| `user` | The identifier of the user. |
| `list` | The identifier of the list. |
| `host` | The identifier of the host. |
| `mac` | The MAC address of the host. |
| `iface` | The interface that sent the magic packet. |
| `result` | `ok`, or `error` if `etherwake` failed. |
| `rc` | Only if `result` is `error`: the exit code of `etherwake`. |

The line of any other request has these fields:

| Field | Description |
|---|---|
| `client` | The IP address of the client, as `uhttpd` gives it (`REMOTE_ADDR`). |
| `user` | The identifier of the user. `-` if the API did not find the user of the token. For `disabled_user`, the disabled user. |
| `method` | The HTTP method. |
| `path` | The part of the path after `/cgi-bin/wol`, without the query string. |
| `status` | The HTTP status of the response. |
| `error` | Only for a refused request: the cause, from the table below. |

| `error` | Status | Cause |
|---|---|---|
| `service_disabled` | `503` | `globals.enabled` is false, or has an invalid value. The API did not read the token. |
| `missing_token` | `401` | The request has no `Authorization` header. |
| `invalid_token` | `401` | The header is not `Bearer <token>`, or the token is not 64 lowercase hexadecimal digits. |
| `unknown_token` | `401` | No user has this token. |
| `disabled_user` | `401` | The token is the token of a disabled user. |
| `unknown_endpoint` | `404` | The path is not one of the three paths of the API. |
| `method_not_allowed` | `405` | The method is not the method of the path. |
| `unknown_list` | `404` | The list does not exist, or the user cannot wake it. |
| `host_not_in_list` | `404` | The host does not exist, is not in the list, or is invalid. |

All `401` responses have the same body. The `error` field gives the cause to the administrator, but not to the client.

### Lines of the CLI and of the tokens

- `wol-manager wake` writes one line for each host, as the API does. The line has `user=admin-cli` and no `client` field.
- A new token writes `token=new user=<user>`, from `wol-manager token` or from the `Generate` button of LuCI.
- `wol-manager revoke` writes `token=revoked user=<user>`.
- If the configuration cannot be written, the token does not change, and no line is written. Then `wol-manager token` and `wol-manager revoke` exit with status 1.
- Other changes of a token write no line. For example, the removal of a user in LuCI, or a change of `token_hash` with `uci`.

### Priorities

| Priority | `logread` shows | Lines |
|---|---|---|
| `info` | `user.info` | A request that succeeded and woke no host. |
| `notice` | `user.notice` | A wake that succeeded. A new or revoked token. |
| `warning` | `user.warn` | A refused request. |
| `err` | `user.err` | A wake that failed. |

## Security

- Each request carries the token. Use HTTPS, or a WireGuard VPN that ends on the router: the tunnel encrypts the request up to the router. Do not send a token over plain HTTP on another network.
- The certificate must match the name or the address in the URL. The default self-signed certificate of `uhttpd` has only the name `OpenWrt`. If the clients use an IP address, make a certificate that has this address.
- If the certificate is self-signed, give it to `curl` with `--cacert`. Do not use `-k` in production.
- `uhttpd` also serves LuCI on the same port. Do not open the API to the WAN without a dedicated firewall rule.
- The API has no rate limit.
- Each refused request writes a line to the system log, also a request without a token. A client that sends many requests can fill the log buffer of the router, and push out the older lines. Limit the access to the API with the firewall. To keep the lines, send the system log to a remote server (`log_ip` in `/etc/config/system`).
