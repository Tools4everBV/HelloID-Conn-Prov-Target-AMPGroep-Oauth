# Change Log

All notable changes to this project will be documented in this file. The format is based on [Keep a Changelog](https://keepachangelog.com), and this project adheres to [Semantic Versioning](https://semver.org).

## [1.0.0] - 12-11-2026

This is the first official release of _HelloID-Conn-Prov-Target-AMPGroep-Oauth_. This release is based on template version _4.2.0_.

### Added

- Account lifecycle: create (with correlation on `employeeId`), update, enable, disable and delete (permanent)
- Permissions of type `roles`: retrieve, grant and revoke
- Entitlement import of accounts
- Entitlement import of `roles` permissions
- Wait-and-retry on HTTP 429 (rate limit) for every request in all actions, waiting the number of seconds in the `retry-after` response header (10 seconds when the header is empty)
