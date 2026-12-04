# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/), and the project adheres to
[Semantic Versioning](https://semver.org/). The API (paths, status codes, JSON
fields) and the UCI options are the public surface.

## [Unreleased]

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
