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

Each wake writes one line to the system log of the router, with the tag `wol-manager`:

```
wol-manager: user=alice list=office host=nas mac=AA:BB:CC:DD:EE:01 iface=br-lan.1 result=ok
wol-manager: user=alice list=lab host=printer mac=AA:BB:CC:DD:EE:03 iface=br-lan.1 result=error 1
```

After `result=error`, the line gives the exit code of `etherwake`. A request that wakes no host writes no line. To read the lines, run `logread -e wol-manager` on the router.

## Security

- Each request carries the token. Use HTTPS, or a WireGuard VPN that ends on the router: the tunnel encrypts the request up to the router. Do not send a token over plain HTTP on another network.
- The certificate must match the name or the address in the URL. The default self-signed certificate of `uhttpd` has only the name `OpenWrt`. If the clients use an IP address, make a certificate that has this address.
- If the certificate is self-signed, give it to `curl` with `--cacert`. Do not use `-k` in production.
- `uhttpd` also serves LuCI on the same port. Do not open the API to the WAN without a dedicated firewall rule.
- The API has no rate limit.
