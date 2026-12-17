# Change Log

All notable changes to this project will be documented in this file. The format is based on [Keep a Changelog](https://keepachangelog.com), and this project adheres to [Semantic Versioning](https://semver.org).

## [1.1.0] - 14-12-2026

### Added

- Wait before the rate limit is reached: after every request the connector reads `X-RateLimit-Limit` and `X-RateLimit-Remaining` and, once 10% or less of the budget is left, waits before the next request. Account and permission actions keep the token limit (60 per minute, shared counter with the API) available for the next action; the imports keep the API limit (500 per minute) available

### Changed

- Requests use `Invoke-WebRequest` instead of `Invoke-RestMethod`, so the response headers are also available on Windows PowerShell 5.1 (on-premises agent)
- Account and permission actions no longer retry on HTTP 429 when the `retry-after` wait would take the action past 25 seconds

## [1.0.0] - 12-11-2026

This is the first official release of _HelloID-Conn-Prov-Target-AMPGroep-Oauth_. This release is based on template version _4.2.0_.

### Added

- Account lifecycle: create (with correlation on `employeeId`), update, enable, disable and delete (permanent)
- Permissions of type `roles`: retrieve, grant and revoke
- Entitlement import of accounts
- Entitlement import of `roles` permissions
- Wait-and-retry on HTTP 429 (rate limit) for every request in all actions, waiting the number of seconds in the `retry-after` response header (10 seconds when the header is empty)
