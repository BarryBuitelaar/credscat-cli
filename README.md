# credscat CLI

This folder contains the `credscat` Swift Package executable that talks to the running credscat macOS app via `DistributedNotificationCenter`.

## Overview

- The CLI is **interactive** by default.
- Most commands send a message to the app and then wait for async responses.
- Some commands resolve `--account` to either an **SSO account** or a **sub-account** by name (using a persisted org-account cache).

## Help

Show supported commands and flags:

```bash
credscat --help
credscat -h
credscat help
```

## Commands

### `list-accounts`
Lists available SSO accounts (interactive selection).

```bash
credscat list-accounts
```

### `list-sub-accounts`

- Without `--account`, lists sub-accounts for a selected SSO account/role.
- With `--account <name>`, acts like a convenience alias that resolves the account first.

```bash
credscat list-sub-accounts
credscat list-sub-accounts --account <name>
```

### `list-roles` / `refresh-roles`

These list or refresh the role list for an SSO account.

```bash
credscat list-roles --account <sso-account-name>
credscat refresh-roles --account <sso-account-name>
```

### `set-credentials`

Sets credentials for an SSO account (interactive mode selection).

```bash
credscat set-credentials --account <sso-account-name>
```

### `get-credentials`

Prints credentials exports for an SSO account or a sub-account by name.

- If `--role` is omitted, the CLI will prompt you to select a role (with a "Refresh role list" option).

```bash
credscat get-credentials --account <account-name>
credscat get-credentials --account <account-name> --role <role>
```

### `open-console`

Opens the AWS console for an SSO account or a sub-account by name.

- If `--role` is omitted, the CLI will prompt you to select a role (with a "Refresh role list" option).

```bash
credscat open-console --account <account-name>
credscat open-console --account <account-name> --role <role>
```

## Interactive flow notes

- If you select `[DEFAULT]` when setting credentials, credentials are applied directly and the CLI will not prompt for “Apply credentials by …”.
- If you select `[PROFILE]`, you may be prompted to export credentials and to choose how to apply them (open a shell or copy a `source ...` command).
