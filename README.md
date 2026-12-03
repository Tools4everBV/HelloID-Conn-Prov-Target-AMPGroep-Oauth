# HelloID-Conn-Prov-Target-AMPGroep-Oauth

> [!IMPORTANT]
> This repository contains the connector and configuration code only. The implementer is responsible to acquire the connection details such as username, password, certificate, etc. You might even need to sign a contract or agreement with the supplier before implementing this connector. Please contact the client's application manager to coordinate the connector requirements.

<p align="center">
  <img src="">
</p>

## Table of contents

- [HelloID-Conn-Prov-Target-AMPGroep-Oauth](#helloid-conn-prov-target-ampgroep-oauth)
  - [Table of contents](#table-of-contents)
  - [Introduction](#introduction)
  - [Supported features](#supported-features)
  - [Getting started](#getting-started)
    - [HelloID Icon URL](#helloid-icon-url)
    - [Requirements](#requirements)
    - [Connection settings](#connection-settings)
    - [Correlation configuration](#correlation-configuration)
    - [Field mapping](#field-mapping)
    - [Account Reference](#account-reference)
  - [Remarks](#remarks)
    - [Concurrent sessions must be set to 1](#concurrent-sessions-must-be-set-to-1)
    - [Full object updates](#full-object-updates)
    - [Rate limiting](#rate-limiting)
    - [Logging](#logging)
  - [Development resources](#development-resources)
    - [API endpoints](#api-endpoints)
    - [API documentation](#api-documentation)
  - [Getting help](#getting-help)
  - [HelloID docs](#helloid-docs)

## Introduction

_HelloID-Conn-Prov-Target-AMPGroep-Oauth_ is a _target_ connector. The AMPGroep OAuth application (AMP back office) provides a set of REST APIs that allow you to programmatically manage its users and their roles.

## Supported features

The following features are available:

| Feature                                   | Supported | Actions                                 | Remarks                                     |
| ----------------------------------------- | --------- | --------------------------------------- | ------------------------------------------- |
| **Account Lifecycle**                     | ✅         | Create, Update, Enable, Disable, Delete | Delete is a permanent delete                |
| **Permissions**                           | ✅         | Retrieve, Grant, Revoke                 | Roles                                       |
| **Resources**                             | ❌         | -                                       |                                             |
| **Entitlement Import: Accounts**          | ✅         | -                                       |                                             |
| **Entitlement Import: Permissions**       | ✅         | -                                       | Roles                                       |
| **Governance Reconciliation Resolutions** | ✅         | -                                       |                                             |

## Getting started

### HelloID Icon URL
URL of the icon used for the HelloID Provisioning target system.
```
https://raw.githubusercontent.com/Tools4everBV/HelloID-Conn-Prov-Target-AMPGroep-Oauth/refs/heads/main/Icon.png
```

### Requirements

- **HelloID on-premises agent**:<br>
  The AMPGroep OAuth application is an internal application that is only reachable from the network of the customer. The connector must run on the HelloID on-premises agent.
- **OAuth2 client credentials**:<br>
  A client ID and client secret of an OAuth2 client credentials application with the scopes `user.query` and `user.manage`.
- **Concurrent sessions**:<br>
  The number of concurrent sessions in HelloID must be set to `1`. See [Concurrent sessions must be set to 1](#concurrent-sessions-must-be-set-to-1).

### Connection settings

The following settings are required to connect to the API.

| Setting      | Description                                                                 | Mandatory |
| ------------ | --------------------------------------------------------------------------- | --------- |
| BaseUrl      | The URL to the AMPGroep OAuth API, without a trailing slash                 | Yes       |
| ClientId     | The client ID of the OAuth2 client credentials application                  | Yes       |
| ClientSecret | The client secret of the OAuth2 client credentials application              | Yes       |

The API is available in a development, acceptance and production environment, each with its own URL. Configure the URL of the environment in `BaseUrl`, for example `https://oauth.<customer>-backoffice.nl` (production) or `https://acc-oauth.<customer>-backoffice.nl` (acceptance).

### Correlation configuration

The correlation configuration is used to specify which properties will be used to match an existing account within _AMPGroep_ to a person in _HelloID_.

| Setting                   | Value                             |
| ------------------------- | --------------------------------- |
| Enable correlation        | `True`                            |
| Person correlation field  | `PersonContext.Person.ExternalId` |
| Account correlation field | `employeeId`                      |

> [!NOTE]
> The API can only look up a user by `employeeId` (`GET /api/hello-id/users/{employeeId}`). The create action fails with a clear error when another account correlation field is configured.

> [!TIP]
> _For more information on correlation, please refer to our correlation [documentation](https://docs.helloid.com/en/provisioning/target-systems/powershell-v2-target-systems/correlation.html) pages_.

### Field mapping

The field mapping can be imported by using the _fieldMapping.json_ file. The field names are identical to the field names of the API, so the mapping is sent 1:1 to the API. A field that is added to the field mapping with the name of an API field is sent without a script change.

### Account Reference

The account reference is populated with the property `employeeId` from _AMPGroep_ (the `Person.ExternalId`).

> [!NOTE]
> The API returns `employeeId` as a number, although the OpenAPI specification describes it as a string. The connector always stores the account reference as a string (create, correlation and both entitlement imports). Otherwise the reference of a correlated or imported account (number) does not match the reference of a created account (string), and the reconciliation reports these accounts as missing.

## Remarks

### Concurrent sessions must be set to 1
> [!IMPORTANT]
> Set the number of concurrent sessions in HelloID to **1**. The API requires the full user object on every update and replaces the complete list of roles on every grant or revoke. Every action reads the current state and sends it back as a whole; with more than one concurrent session, two actions for the same person can overwrite each other's changes (for example two roles granted at the same time, where only one remains).

### Full object updates
- The update, enable and disable actions first retrieve the user (`GET /api/hello-id/users/{employeeId}`) and send the complete user object back with `PATCH`, with the changed fields merged in. Fields that are not sent would otherwise be lost.
- The update action compares only the fields of the field mapping (as text, case-sensitive) and only sends a `PATCH` when at least one of them differs.

### Rate limiting
- The API reports its rate limit in the response headers `x-ratelimit-limit`, `x-ratelimit-remaining`, `x-ratelimit-reset` (Unix timestamp in seconds) and, on HTTP 429, `retry-after` (seconds to wait). During testing the limit was 60 requests per minute.
- All actions retry every request on HTTP 429, including the token request. Before the next call the connector waits the number of seconds in the `retry-after` header. When that header is empty, a fixed wait time of 10 seconds is used.
  - Account and permission actions (create, update, enable, disable, delete, grant, revoke and retrieve permissions) retry a request once. When the request still receives HTTP 429, the action fails, the error is reported in the audit log and HelloID retries the action later.
  - The account and permission entitlement imports retry a request at most 5 times. When a request still receives HTTP 429 after the fifth retry, the import fails.

### Logging
- Every HTTP 429 response is logged as a warning with the request and the rate limit headers: `Rate limit reached (HTTP 429) for [<method> <uri>]. x-ratelimit-reset: [<x>], retry-after: [<x>], x-ratelimit-remaining: [<x>], x-ratelimit-limit: [<x>]`. An empty value means the header was not in the response.

## Development resources

### API endpoints

The following endpoints are used by the connector

| Endpoint                                  | HTTP Method        | Description                                                        |
| ----------------------------------------- | ------------------ | ------------------------------------------------------------------ |
| /oauth/token                              | POST               | Retrieve an access token (client credentials, JSON body)           |
| /api/hello-id/users                       | GET, POST          | Retrieve all users (import) and create a user                      |
| /api/hello-id/users/{employeeId}          | GET, PATCH, DELETE | Retrieve, update (full object), enable/disable and delete a user   |
| /api/hello-id/users/{employeeId}/roles    | GET, PATCH         | Retrieve the roles of a user and replace the complete list of roles |
| /api/hello-id/roles                       | GET                | Retrieve all roles                                                 |

### API documentation

There is no public online API documentation. An OpenAPI specification of the API is available internally.

## Getting help

> [!TIP]
> _For more information on how to configure a HelloID PowerShell connector, please refer to our [documentation](https://docs.helloid.com/en/provisioning/target-systems/powershell-v2-target-systems.html) pages_.

## HelloID docs

The official HelloID documentation can be found at: https://docs.helloid.com/
