# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/), and the project adheres to
[Semantic Versioning](https://semver.org/). The API (paths, status codes, JSON
fields) and the UCI options are the public surface.

## [Unreleased]

### Added

- The syslog lines of the API give the IP address of the client: `client=`.
- A syslog line for each request to the API that wakes no host: a read of the lists, a refused request (`401`, `404`, `405`, `503`), or the wake of a list with no valid host. For a refused request, `error=` gives the cause, also the cause of a `401`, which the response does not give.
- A syslog line for each new or revoked token from `wol-manager token`, `wol-manager revoke` or the `Generate` button of LuCI. The line does not give the token. Other changes of a token, for example the removal of a user in LuCI, write no line.
- Syslog priorities: `info`, `notice`, `warning` and `err`.
- The values in the syslog lines are encoded (`%XX`) and cut to 128 characters, so a request path cannot add a field or a line.

### Changed

- The syslog line of a wake that failed gives the exit code of `etherwake` in a field: `result=error rc=1`. Before, it was `result=error 1`.
- The syslog lines of the API begin with `client=`.
- In the library `wol_manager`, `wake(host, who)` takes an object of syslog fields for `who`. A string, as in 1.0.0, gives no field, and the wake still occurs. `authenticate()` replaces `user_by_token()`. The library is not part of the public surface.

### Fixed

- An install or an upgrade of `wol-manager` reloads `rpcd`. Before, the `Generate` button of LuCI used the previous version of the library until the next restart of `rpcd`.
- `wol-manager token`, `wol-manager revoke` and the `Generate` button of LuCI fail if the configuration cannot be written, for example when the overlay is full. Before, they reported a success, and the token did not change.

## [1.0.0] - 2026-12-04

First release. The package needs OpenWrt 25.12 or later (apk). The LuCI page
is in the package `luci-app-wol-manager`, from its own repository.

### Added

- HTTP API at `/cgi-bin/wol`: list the allowed host lists, wake a list, wake one host of a list.
- Bearer token per user. Only the SHA-256 hash of a token is stored.
- A list that the user cannot wake gets `404`, as a list that does not exist, so that a token does not show the lists of other users.
- UCI configuration `wol_manager`: hosts, host lists, users and the lists each user can wake. `enabled` takes the boolean words of UCI.
- CLI `wol-manager`: `token`, `revoke`, `show`, `wake`, `check`. `check` reports invalid values, missing hosts or lists, and a host or list given twice.
- One syslog line per wake, with the user, the list, the host and the result.

[Unreleased]: https://github.com/raspbeguy/wol-manager/compare/v1.0.0...HEAD
[1.0.0]: https://github.com/raspbeguy/wol-manager/releases/tag/v1.0.0
