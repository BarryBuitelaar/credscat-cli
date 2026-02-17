//
//  commands.swift
//  credscat
//
//  Created by Barry Buitelaar on 12/02/2026.
//

import Foundation

enum CLICommand: String {
    case listAccounts = "list-accounts"
    case resolveAccount = "resolve-account"
    case getCredentials = "get-credentials"
    case openConsole = "open-console"
    case listIntegrations = "list-integrations"
    case login = "login"
    case loginAccount = "login-account"
    case listRoles = "list-roles"
    case refreshRoles = "refresh-roles"
    case listSubAccounts = "list-sub-accounts"
    case setCredentials = "set-credentials"
    case assumeSubAccount = "assume-sub-account"
    case exportSubAccount = "export-sub-account"
    case openShellWithCredentials = "open-shell-with-credentials"
    case openAWSConsole = "open-aws-console"
    case openAWSConsoleSSO = "open-aws-console-sso"
    case unknown

    static func from(_ command: String) -> CLICommand {
        return CLICommand(rawValue: command) ?? .unknown
    }
}

struct CredsCatCLI {
    enum InteractiveFlow {
        case none
        case listAccounts
        case listSubAccountsByName
        case resolveAccount
    }

    enum ListAccountsMode {
        case selectAccount
        case awaitingFollowup
        case awaitingSubAccountSelection
        case awaitingAssumeResult
    }

    enum RoleSelectionPurpose {
        case listSubAccounts
        case openAWSConsoleSSOAccount
        case subAccountAction
        case getCredentialsSSOAccount
        case getCredentialsSubAccount
    }

    enum ExportApplyMode {
        case copySource
        case openShell
    }

    static let promptSetCredentialsTitle = "Set credentials as:"
    static let promptSetCredentialsOptions = ["[PROFILE]", "[DEFAULT]"]

    static let promptSelectRoleTitle = "Select a role:"
    static let promptRefreshRoleOption = "Refresh role list"

    static let promptChooseActionTitle = "Choose an action:"
    static let promptChooseActionOptionsSSOAccount = ["List sub accounts", "Set credentials", "Open AWS Console"]
    static let promptChooseActionOptionsSubAccount = ["Open AWS Console", "Export Credentials"]

    static let promptSelectAccountTitle = "Select an account:"
    static let promptSelectSubAccountTitle = "Select a sub account:"

    static let promptExportCredentialsTitle = "Export credentials to terminal?"
    static let promptYesNoOptions = ["No", "Yes"]

    static let promptApplyCredentialsTitle = "Apply credentials by:"
    static let promptApplyCredentialsOptions = ["Open shell with credentials", "Copy source command"]

    private static func printHelp() {
        let helpText = """
Usage:
  credscat <command> [--account <name>] [--role <role>] [--refresh]

Commands:
  login
  list-accounts
  open-console
  get-credentials

Flags:
  --account <name>        Account name (SSO account or sub-account, depending on command)
  --role <role>           Optional role to skip role prompt
  --refresh               Refresh role/org-account data when needed
  --help, -h              Show this help

Examples:
  credscat login
  credscat list-accounts

  credscat open-console --account account-name --role admin
  credscat open-console --account account-name

  credscat get-credentials --account account-name --role admin
  credscat get-credentials --account account-name
"""

        print(helpText)
    }

    static var listAccountsMode: ListAccountsMode = .selectAccount
    static var selectedAccountId: String?
    static var selectedOrganizationRole: String?
    static var pendingFollowupCommand: CLICommand?
    static var pendingRoleAccountId: String?
    static var roleSelectionPurpose: RoleSelectionPurpose = .listSubAccounts
    static var pendingExportSubAccountId: String?
    static var pendingSubAccountIdForAction: String?
    static var shouldExportAfterAssume: Bool = false
    static var exportApplyMode: ExportApplyMode = .copySource
    static var isInteractiveListAccounts: Bool = true
    static var interactiveFlow: InteractiveFlow = .none
    static var getAccountRefresh: Bool = false
    enum GetAccountRequestedAction {
        case none
        case openConsole
        case exportCredentials
    }
    static var getAccountRequestedAction: GetAccountRequestedAction = .none
    static var getAccountRoleOverride: String?
    static var resolvedSubAccountId: String?
    static var resolvedSubAccountRole: String?
    static var topLevelCommand: CLICommand?

    struct ParsedArgs {
        let command: String
        let accountName: String?
        let refresh: Bool
        let role: String?
    }

    static func main() {
        let args = CommandLine.arguments.dropFirst()

        if args.contains("--help") || args.contains("-h") || args.first == "help" {
            printHelp()
            return
        }

        guard let parsed = parseArgs(args) else {
            print("Usage: credscat <command> [--account <name>]")
            return
        }

        let command = parsed.command
        topLevelCommand = CLICommand.from(command)

        if topLevelCommand == .resolveAccount || topLevelCommand == .unknown {
            print("Unknown command")
            exit(1)
        }
        let accountName = parsed.accountName
        getAccountRefresh = parsed.refresh
        getAccountRequestedAction = .none
        if topLevelCommand == .openConsole {
            getAccountRequestedAction = .openConsole
        }
        if topLevelCommand == .getCredentials {
            getAccountRequestedAction = .exportCredentials
        }

        getAccountRoleOverride = parsed.role?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let role = getAccountRoleOverride, role.isEmpty {
            getAccountRoleOverride = nil
        }
        if command == CLICommand.listAccounts.rawValue && accountName != nil {
            print("list-accounts does not support --account.")
            exit(1)
        }

        isInteractiveListAccounts = (command == CLICommand.listAccounts.rawValue)
        interactiveFlow = .none
        if command == CLICommand.listAccounts.rawValue {
            interactiveFlow = .listAccounts
        }
        if command == CLICommand.listSubAccounts.rawValue, accountName != nil {
            interactiveFlow = .listSubAccountsByName
        }
        if command == CLICommand.resolveAccount.rawValue {
            print("Unknown command")
            exit(1)
        }

        if command == CLICommand.openConsole.rawValue, accountName != nil {
            interactiveFlow = .resolveAccount
        }

        if command == CLICommand.getCredentials.rawValue, accountName != nil {
            interactiveFlow = .resolveAccount
        }

        let center = DistributedNotificationCenter.default()
        let responseName = NSNotification.Name("CredsCatCLIResponse")

        let observer = center.addObserver(forName: responseName, object: nil, queue: nil) { notification in
            if let result = notification.userInfo?["result"] as? String {
                handleResponse(command: command, result: result)

                if command != CLICommand.login.rawValue && interactiveFlow == .none {
                    exit(0)
                }
            }
        }

        let messageToSend: String
        switch CLICommand.from(command) {
        case .listAccounts:
            messageToSend = command
        case .openConsole:
            guard let accountName, !accountName.isEmpty else {
                print("Missing required flag: --account")
                exit(1)
            }
            // Resolve by name first (SSO or sub-account). After resolution, reuse the existing
            // role selection and sub-account action flows.
            messageToSend = getAccountRefresh
                ? "\(CLICommand.resolveAccount.rawValue):\(accountName)|refresh"
                : "\(CLICommand.resolveAccount.rawValue):\(accountName)"
        case .getCredentials:
            guard let accountName, !accountName.isEmpty else {
                print("Missing required flag: --account")
                exit(1)
            }
            messageToSend = getAccountRefresh
                ? "\(CLICommand.resolveAccount.rawValue):\(accountName)|refresh"
                : "\(CLICommand.resolveAccount.rawValue):\(accountName)"
        case .listSubAccounts:
            if let accountName, !accountName.isEmpty {
                messageToSend = getAccountRefresh
                    ? "\(CLICommand.resolveAccount.rawValue):\(accountName)|refresh"
                    : "\(CLICommand.resolveAccount.rawValue):\(accountName)"
            } else {
                messageToSend = command
            }
        default:
            messageToSend = command
        }

        CLIUtils.sendCommandToApp(messageToSend, showLoading: true)
        RunLoop.current.run()
        center.removeObserver(observer)
    }

    private static func handleResponse(command: String, result: String) {
        CLIUtils.stopLoadingIndicator()

        if command == CLICommand.login.rawValue {
            handleLoginResponse(result)
            return
        }

        if interactiveFlow == .listAccounts {
            handleListAccountsResponse(result)
            return
        }

        if interactiveFlow == .listSubAccountsByName {
            handleListSubAccountsByNameResponse(result)
            return
        }

        if interactiveFlow == .resolveAccount {
            handleResolveAccountResponse(result)
            return
        }

        if command == CLICommand.listAccounts.rawValue {
            print(result)
            return
        }

        print(result)
    }

    private static func handleResolveAccountResponse(_ result: String) {
        resolvedSubAccountId = nil
        resolvedSubAccountRole = nil
        pendingSubAccountIdForAction = nil

        if result.hasPrefix("Multiple accounts match:") {
            let lines = result
                .split(whereSeparator: \.isNewline)
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }

            let rows = Array(lines.dropFirst()).filter { !$0.isEmpty }
            if rows.isEmpty {
                print(result)
                exit(1)
            }

            let parsedMatches: [ParsedSubAccountMatch] = rows.compactMap { parseSubAccountMatchRow($0) }
            if parsedMatches.isEmpty {
                print(result)
                exit(1)
            }

            let uniquePairs = Set(parsedMatches.map { "\($0.ssoAccountId)|\($0.subAccountId)" })
            if uniquePairs.count == 1 {
                let ssoAccountId = parsedMatches[0].ssoAccountId
                let subAccountId = parsedMatches[0].subAccountId
                let uniqueRoles = Array(Set(parsedMatches.map { $0.role })).filter { !$0.isEmpty }.sorted()

                let role: String
                if let forcedRole = getAccountRoleOverride {
                    guard uniqueRoles.contains(forcedRole) else {
                        let available = uniqueRoles.joined(separator: ", ")
                        print("Role not found: \(forcedRole)\nAvailable roles: \(available)")
                        exit(1)
                    }
                    role = forcedRole
                } else {
                    let options = uniqueRoles + [promptRefreshRoleOption]
                    let selectedIndex = CLIUtils.interactiveSelect(
                        title: promptSelectRoleTitle,
                        options: options
                    )
                    if selectedIndex == options.count - 1 {
                        selectedAccountId = ssoAccountId
                        resolvedSubAccountId = subAccountId
                        interactiveFlow = .listAccounts
                        listAccountsMode = .awaitingFollowup
                        roleSelectionPurpose = .subAccountAction
                        pendingSubAccountIdForAction = subAccountId
                        pendingFollowupCommand = .refreshRoles
                        pendingRoleAccountId = ssoAccountId
                        CLIUtils.sendCommandToApp("\(CLICommand.refreshRoles.rawValue):\(ssoAccountId)", showLoading: true)
                        return
                    }
                    role = uniqueRoles[selectedIndex]
                }

                selectedAccountId = ssoAccountId
                selectedOrganizationRole = role
                resolvedSubAccountId = subAccountId
                pendingSubAccountIdForAction = subAccountId
                interactiveFlow = .listAccounts
                let forced: SubAccountAction?
                switch getAccountRequestedAction {
                case .openConsole:
                    forced = .openConsole
                case .exportCredentials:
                    forced = .exportCredentials
                case .none:
                    forced = nil
                }
                performSubAccountAction(
                    ssoAccountId: ssoAccountId,
                    subAccountId: subAccountId,
                    role: role,
                    forcedAction: forced
                )
                return
            }

            let selectedIndex = CLIUtils.interactiveSelect(title: promptSelectAccountTitle, options: rows)
            let selectedRow = rows[selectedIndex]
            guard let picked = parseSubAccountMatchRow(selectedRow) else {
                print(result)
                exit(1)
            }

            selectedAccountId = picked.ssoAccountId
            selectedOrganizationRole = picked.role.isEmpty ? nil : picked.role
            resolvedSubAccountId = picked.subAccountId
            resolvedSubAccountRole = picked.role.isEmpty ? nil : picked.role

            interactiveFlow = .listAccounts
            listAccountsMode = .awaitingFollowup
            roleSelectionPurpose = (topLevelCommand == .getCredentials) ? .getCredentialsSubAccount : .subAccountAction
            pendingSubAccountIdForAction = picked.subAccountId
            pendingFollowupCommand = .listRoles
            pendingRoleAccountId = picked.ssoAccountId
            CLIUtils.sendCommandToApp("\(CLICommand.listRoles.rawValue):\(picked.ssoAccountId)", showLoading: true)
            return
        }

        if result.hasPrefix("SUB:") {
            // Expected format: SUB:<name> - <subId>|SSO:<ssoId>|ROLE:<role>
            let parts = result.split(separator: "|", omittingEmptySubsequences: false)
            guard parts.count >= 3 else {
                print(result)
                exit(1)
            }

            let subPart = String(parts[0])
            let ssoPart = String(parts[1])

            guard ssoPart.hasPrefix("SSO:") else {
                print(result)
                exit(1)
            }

            let ssoAccountId = String(ssoPart.dropFirst("SSO:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            let selectedRow = String(subPart.dropFirst("SUB:".count)).trimmingCharacters(in: .whitespacesAndNewlines)

            let delimiter = " - "
            guard let range = selectedRow.range(of: delimiter, options: String.CompareOptions.backwards) else {
                print(result)
                exit(1)
            }

            let subAccountId = String(selectedRow[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            if ssoAccountId.isEmpty || subAccountId.isEmpty {
                print(result)
                exit(1)
            }

            selectedAccountId = ssoAccountId
            resolvedSubAccountId = subAccountId

            // Reuse the list-accounts state machine so role selection behaves identically,
            // then after role selection we will show a sub-account action menu.
            interactiveFlow = .listAccounts
            listAccountsMode = .awaitingFollowup
            roleSelectionPurpose = (topLevelCommand == .getCredentials) ? .getCredentialsSubAccount : .subAccountAction
            pendingSubAccountIdForAction = subAccountId
            pendingFollowupCommand = .listRoles
            pendingRoleAccountId = ssoAccountId
            CLIUtils.sendCommandToApp("\(CLICommand.listRoles.rawValue):\(ssoAccountId)", showLoading: true)
            return
        }

        let selectedRow = result.trimmingCharacters(in: .whitespacesAndNewlines)
        let delimiter = " - "
        guard let range = selectedRow.range(of: delimiter, options: String.CompareOptions.backwards) else {
            print(result)
            exit(1)
        }

        let accountId = String(selectedRow[range.upperBound...]).trimmingCharacters(in: .whitespaces)
        if accountId.isEmpty {
            print("Invalid account selection.")
            exit(1)
        }

        selectedAccountId = accountId

        if getAccountRequestedAction != .none {
            // For open-console / export-credentials, skip the generic "Choose an action" menu.
            interactiveFlow = .listAccounts
            listAccountsMode = .awaitingFollowup
            pendingFollowupCommand = .listRoles
            pendingRoleAccountId = accountId
            roleSelectionPurpose = (getAccountRequestedAction == .openConsole)
                ? .openAWSConsoleSSOAccount
                : .getCredentialsSSOAccount
            CLIUtils.sendCommandToApp("\(CLICommand.listRoles.rawValue):\(accountId)", showLoading: true)
            return
        }

        if topLevelCommand == .getCredentials {
            interactiveFlow = .listAccounts
            listAccountsMode = .awaitingFollowup
            roleSelectionPurpose = .getCredentialsSSOAccount
            pendingFollowupCommand = .listRoles
            pendingRoleAccountId = accountId
            CLIUtils.sendCommandToApp("\(CLICommand.listRoles.rawValue):\(accountId)", showLoading: true)
            return
        }

        let actionIndex = CLIUtils.interactiveSelect(
            title: promptChooseActionTitle,
            options: promptChooseActionOptionsSSOAccount
        )

        // After initial account resolution, reuse the normal list-accounts interactive state machine
        // so role selection and refresh options behave identically.
        interactiveFlow = .listAccounts

        listAccountsMode = .awaitingFollowup
        let effectiveActionIndex: Int
        switch getAccountRequestedAction {
        case .none:
            effectiveActionIndex = actionIndex
        case .openConsole:
            effectiveActionIndex = 2
        case .exportCredentials:
            effectiveActionIndex = 1
        }

        if effectiveActionIndex == 0 {
            roleSelectionPurpose = .listSubAccounts
            pendingFollowupCommand = .listRoles
            pendingRoleAccountId = accountId
            CLIUtils.sendCommandToApp("\(CLICommand.listRoles.rawValue):\(accountId)", showLoading: true)
        } else if effectiveActionIndex == 1 {
            let modeIndex = CLIUtils.interactiveSelect(
                title: promptSetCredentialsTitle,
                options: promptSetCredentialsOptions
            )
            let mode = (modeIndex == 1) ? "default" : "profile"
            configureOptionalExport(accountId: accountId, mode: mode)
            pendingFollowupCommand = .setCredentials
            if shouldExportAfterAssume {
                listAccountsMode = .awaitingAssumeResult
            }
            CLIUtils.sendCommandToApp("\(CLICommand.setCredentials.rawValue):\(accountId)|\(mode)", showLoading: true)
        } else {
            roleSelectionPurpose = .openAWSConsoleSSOAccount
            pendingFollowupCommand = .listRoles
            pendingRoleAccountId = accountId
            CLIUtils.sendCommandToApp("\(CLICommand.listRoles.rawValue):\(accountId)", showLoading: true)
        }
    }

    enum SubAccountAction {
        case openConsole
        case exportCredentials
    }

    private static func handleListSubAccountsByNameResponse(_ result: String) {
        switch listAccountsMode {
        case .selectAccount:
            if result.hasPrefix("SUB:") || result.hasPrefix("Multiple accounts match:") {
                print(result)
                exit(1)
            }
            let selectedRow = result.trimmingCharacters(in: .whitespacesAndNewlines)
            let delimiter = " - "
            guard let range = selectedRow.range(of: delimiter, options: String.CompareOptions.backwards) else {
                print(result)
                exit(1)
            }

            let accountId = String(selectedRow[range.upperBound...]).trimmingCharacters(in: .whitespaces)

            if accountId.isEmpty {
                print("Invalid account selection.")
                exit(1)
            }

            selectedAccountId = accountId
            roleSelectionPurpose = .listSubAccounts
            listAccountsMode = .awaitingFollowup
            pendingFollowupCommand = .listRoles
            pendingRoleAccountId = accountId
            CLIUtils.sendCommandToApp("\(CLICommand.listRoles.rawValue):\(accountId)", showLoading: true)

        default:
            handleListAccountsResponse(result)
        }
    }

    private static func handleLoginResponse(_ result: String) {
        let options = result.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }

        if options.isEmpty {
            print("No options available.")
            exit(0)
        }

        var currentSelection = 0

        while true {
            CLIUtils.clearConsole()

            for (index, option) in options.enumerated() {
                if index == currentSelection {
                    print("\u{001B}[48;5;69m\(option)\u{001B}[0m")
                } else {
                    print("\(option)")
                }
            }

            print("\nUse up/down arrows to navigate. Press Enter to select...")

            let key = CLIUtils.readKey()
            switch key {
            case "\u{1b}[A":
                currentSelection = (currentSelection > 0) ? currentSelection - 1 : options.count - 1
            case "\u{1b}[B":
                currentSelection = (currentSelection < options.count - 1) ? currentSelection + 1 : 0
            case "\r", "\n":
                let selectedAccount = options[currentSelection]
                print("Selected: \(selectedAccount)")
                CLIUtils.sendCommandToApp("\(CLICommand.loginAccount.rawValue):\(selectedAccount)", showLoading: false)
                exit(0)
            default:
                break
            }
        }
    }

    private static func handleListAccountsResponse(_ result: String) {
        switch listAccountsMode {
        case .selectAccount:
            let rows = result
                .split(whereSeparator: \.isNewline)
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && $0 != "None" }

            if rows.isEmpty {
                print("No accounts available.")
                exit(0)
            }

            let selectedIndex = CLIUtils.interactiveSelect(title: promptSelectAccountTitle, options: rows)
            let selectedRow = rows[selectedIndex]
            let delimiter = " - "
            let accountId: String
            if let range = selectedRow.range(of: delimiter, options: String.CompareOptions.backwards) {
                accountId = String(selectedRow[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            } else {
                accountId = ""
            }

            if accountId.isEmpty {
                print("Invalid account selection.")
                exit(1)
            }

            selectedAccountId = accountId

            let actionIndex = CLIUtils.interactiveSelect(
                title: promptChooseActionTitle,
                options: promptChooseActionOptionsSSOAccount
            )

            listAccountsMode = .awaitingFollowup
            if actionIndex == 0 {
                roleSelectionPurpose = .listSubAccounts
                pendingFollowupCommand = .listRoles
                pendingRoleAccountId = accountId
                CLIUtils.sendCommandToApp("\(CLICommand.listRoles.rawValue):\(accountId)", showLoading: true)
            } else if actionIndex == 1 {
                let modeIndex = CLIUtils.interactiveSelect(
                    title: promptSetCredentialsTitle,
                    options: promptSetCredentialsOptions
                )
                let mode = (modeIndex == 1) ? "default" : "profile"
                configureOptionalExport(accountId: accountId, mode: mode)
                pendingFollowupCommand = .setCredentials
                if shouldExportAfterAssume {
                    listAccountsMode = .awaitingAssumeResult
                }
                CLIUtils.sendCommandToApp("\(CLICommand.setCredentials.rawValue):\(accountId)|\(mode)", showLoading: true)
            } else {
                roleSelectionPurpose = .openAWSConsoleSSOAccount
                pendingFollowupCommand = .listRoles
                pendingRoleAccountId = accountId
                CLIUtils.sendCommandToApp("\(CLICommand.listRoles.rawValue):\(accountId)", showLoading: true)
            }

        case .awaitingFollowup:
            guard let pending = pendingFollowupCommand else {
                print(result)
                exit(0)
            }

            if pending == .setCredentials {
                if shouldExportAfterAssume {
                    if result.hasPrefix("Error") {
                        print(result)
                        exit(1)
                    }
                    guard let accountId = pendingExportSubAccountId, !accountId.isEmpty else {
                        print(result)
                        exit(0)
                    }
                    print(result)
                    shouldExportAfterAssume = false
                    listAccountsMode = .awaitingFollowup
                    pendingFollowupCommand = .exportSubAccount
                    CLIUtils.sendCommandToApp("\(CLICommand.exportSubAccount.rawValue):\(accountId)", showLoading: true)
                    return
                }
                print(result)
                exit(0)
            }

            if pending == .openShellWithCredentials {
                print(result)
                exit(0)
            }

            if pending == .openAWSConsole {
                print(result)
                exit(0)
            }

            if pending == .openAWSConsoleSSO {
                print(result)
                exit(0)
            }

            if pending == .listRoles {
                guard let accountId = pendingRoleAccountId ?? selectedAccountId, !accountId.isEmpty else {
                    print("Invalid account selection.")
                    exit(1)
                }

                let rows = result
                    .split(whereSeparator: \.isNewline)
                    .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty && $0 != "None" }

                if let forcedRole = getAccountRoleOverride {
                    guard rows.contains(forcedRole) else {
                        let available = rows.joined(separator: ", ")
                        print("Role not found: \(forcedRole)\nAvailable roles: \(available)")
                        exit(1)
                    }

                    selectedOrganizationRole = forcedRole
                    switch roleSelectionPurpose {
                    case .listSubAccounts:
                        pendingFollowupCommand = .listSubAccounts
                        CLIUtils.sendCommandToApp("\(CLICommand.listSubAccounts.rawValue):\(accountId)|\(forcedRole)", showLoading: true)
                    case .openAWSConsoleSSOAccount:
                        pendingFollowupCommand = .openAWSConsoleSSO
                        CLIUtils.sendCommandToApp("\(CLICommand.openAWSConsoleSSO.rawValue):\(accountId)|\(forcedRole)", showLoading: true)
                    case .subAccountAction:
                        guard let subAccountId = pendingSubAccountIdForAction ?? resolvedSubAccountId, !subAccountId.isEmpty else {
                            print("Invalid sub account selection.")
                            exit(1)
                        }
                        let forced: SubAccountAction?
                        switch getAccountRequestedAction {
                        case .openConsole:
                            forced = .openConsole
                        case .exportCredentials:
                            forced = .exportCredentials
                        case .none:
                            forced = nil
                        }
                        performSubAccountAction(
                            ssoAccountId: accountId,
                            subAccountId: subAccountId,
                            role: forcedRole,
                            forcedAction: forced
                        )
                    case .getCredentialsSSOAccount:
                        let modeIndex = CLIUtils.interactiveSelect(
                            title: promptSetCredentialsTitle,
                            options: promptSetCredentialsOptions
                        )
                        let mode = (modeIndex == 1) ? "default" : "profile"
                        configureOptionalExport(accountId: accountId, mode: mode)
                        pendingFollowupCommand = .setCredentials
                        if shouldExportAfterAssume {
                            listAccountsMode = .awaitingAssumeResult
                            pendingExportSubAccountId = accountId
                        }
                        CLIUtils.sendCommandToApp(
                            "\(CLICommand.setCredentials.rawValue):\(accountId)|\(mode)|\(forcedRole)",
                            showLoading: true
                        )
                    case .getCredentialsSubAccount:
                        guard let subAccountId = pendingSubAccountIdForAction ?? resolvedSubAccountId, !subAccountId.isEmpty else {
                            print("Invalid sub account selection.")
                            exit(1)
                        }
                        performSubAccountAction(
                            ssoAccountId: accountId,
                            subAccountId: subAccountId,
                            role: forcedRole,
                            forcedAction: .exportCredentials
                        )
                    }
                    return
                }

                let options = rows + [promptRefreshRoleOption]
                let selectedIndex = CLIUtils.interactiveSelect(title: promptSelectRoleTitle, options: options)
                if selectedIndex == options.count - 1 {
                    listAccountsMode = .awaitingFollowup
                    pendingFollowupCommand = .refreshRoles
                    pendingRoleAccountId = accountId
                    CLIUtils.sendCommandToApp("\(CLICommand.refreshRoles.rawValue):\(accountId)", showLoading: true)
                    return
                }

                if rows.isEmpty {
                    print("No roles available.")
                    exit(0)
                }

                let role = rows[selectedIndex]
                selectedOrganizationRole = role

                switch roleSelectionPurpose {
                case .listSubAccounts:
                    pendingFollowupCommand = .listSubAccounts
                    CLIUtils.sendCommandToApp("\(CLICommand.listSubAccounts.rawValue):\(accountId)|\(role)", showLoading: true)
                case .openAWSConsoleSSOAccount:
                    pendingFollowupCommand = .openAWSConsoleSSO
                    // Account-level console open: ssoAccountId|role
                    CLIUtils.sendCommandToApp("\(CLICommand.openAWSConsoleSSO.rawValue):\(accountId)|\(role)", showLoading: true)
                case .subAccountAction:
                    guard let subAccountId = pendingSubAccountIdForAction ?? resolvedSubAccountId, !subAccountId.isEmpty else {
                        print("Invalid sub account selection.")
                        exit(1)
                    }

                    let forced: SubAccountAction?
                    switch getAccountRequestedAction {
                    case .openConsole:
                        forced = .openConsole
                    case .exportCredentials:
                        forced = .exportCredentials
                    case .none:
                        forced = nil
                    }
                    performSubAccountAction(ssoAccountId: accountId, subAccountId: subAccountId, role: role, forcedAction: forced)
                    return
                case .getCredentialsSSOAccount:
                    let modeIndex = CLIUtils.interactiveSelect(
                        title: promptSetCredentialsTitle,
                        options: promptSetCredentialsOptions
                    )
                    let mode = (modeIndex == 1) ? "default" : "profile"
                    configureOptionalExport(accountId: accountId, mode: mode)
                    pendingFollowupCommand = .setCredentials
                    if shouldExportAfterAssume {
                        listAccountsMode = .awaitingAssumeResult
                        pendingExportSubAccountId = accountId
                    }
                    CLIUtils.sendCommandToApp(
                        "\(CLICommand.setCredentials.rawValue):\(accountId)|\(mode)|\(role)",
                        showLoading: true
                    )
                    return
                case .getCredentialsSubAccount:
                    guard let subAccountId = pendingSubAccountIdForAction ?? resolvedSubAccountId, !subAccountId.isEmpty else {
                        print("Invalid sub account selection.")
                        exit(1)
                    }
                    performSubAccountAction(
                        ssoAccountId: accountId,
                        subAccountId: subAccountId,
                        role: role,
                        forcedAction: .exportCredentials
                    )
                    return
                }
                return
            }

            if pending == .refreshRoles {
                pendingFollowupCommand = .listRoles
                if let accountId = pendingRoleAccountId, !accountId.isEmpty {
                    CLIUtils.sendCommandToApp("\(CLICommand.listRoles.rawValue):\(accountId)", showLoading: true)
                    return
                }
                print(result)
                exit(0)
            }

            if pending == .exportSubAccount {
                handleExportSubAccountResponse(result)
                return
            }

            handleSubAccountsListResponse(result)

        case .awaitingSubAccountSelection:
            break

        case .awaitingAssumeResult:
            if shouldExportAfterAssume {
                if result.hasPrefix("Error") {
                    print(result)
                    exit(1)
                }
                guard let subAccountId = pendingExportSubAccountId, !subAccountId.isEmpty else {
                    print(result)
                    exit(0)
                }

                print(result)
                shouldExportAfterAssume = false
                listAccountsMode = .awaitingFollowup
                pendingFollowupCommand = .exportSubAccount
                CLIUtils.sendCommandToApp("\(CLICommand.exportSubAccount.rawValue):\(subAccountId)", showLoading: true)
            } else {
                print(result)
                exit(0)
            }
        }
    }

    private static func handleSubAccountsListResponse(_ result: String) {
        let rows = result
            .split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0 != "None" }

        if rows.isEmpty {
            print("No sub accounts available.")
            exit(0)
        }

        let selectedIndex = CLIUtils.interactiveSelect(title: promptSelectSubAccountTitle, options: rows)
        let selectedRow = rows[selectedIndex]
        let delimiter = " - "
        let subAccountId: String
        if let range = selectedRow.range(of: delimiter, options: String.CompareOptions.backwards) {
            subAccountId = String(selectedRow[range.upperBound...]).trimmingCharacters(in: .whitespaces)
        } else {
            subAccountId = ""
        }

        guard let ssoAccountId = selectedAccountId, !ssoAccountId.isEmpty, !subAccountId.isEmpty else {
            print("Invalid sub account selection.")
            exit(1)
        }

        let actionIndex = CLIUtils.interactiveSelect(
            title: promptChooseActionTitle,
            options: promptChooseActionOptionsSubAccount
        )

        if actionIndex == 0 {
            listAccountsMode = .awaitingFollowup
            pendingFollowupCommand = .openAWSConsole
            if let role = selectedOrganizationRole, !role.isEmpty {
                CLIUtils.sendCommandToApp("\(CLICommand.openAWSConsole.rawValue):\(ssoAccountId)|\(subAccountId)|\(role)", showLoading: true)
            } else {
                CLIUtils.sendCommandToApp("\(CLICommand.openAWSConsole.rawValue):\(ssoAccountId)|\(subAccountId)", showLoading: true)
            }
            return
        }

        let modeIndex = CLIUtils.interactiveSelect(
            title: promptSetCredentialsTitle,
            options: promptSetCredentialsOptions
        )
        let mode = (modeIndex == 1) ? "default" : "profile"

        if mode == "profile" {
            let exportIndex = CLIUtils.interactiveSelect(
                title: promptExportCredentialsTitle,
                options: promptYesNoOptions
            )
            shouldExportAfterAssume = (exportIndex == 1)
            pendingExportSubAccountId = subAccountId

            if shouldExportAfterAssume {
                let applyIndex = CLIUtils.interactiveSelect(
                    title: promptApplyCredentialsTitle,
                    options: promptApplyCredentialsOptions
                )
                exportApplyMode = (applyIndex == 0) ? .openShell : .copySource
            }
        } else {
            shouldExportAfterAssume = false
            pendingExportSubAccountId = nil
        }

        listAccountsMode = .awaitingAssumeResult
        if let role = selectedOrganizationRole, !role.isEmpty {
            CLIUtils.sendCommandToApp("\(CLICommand.assumeSubAccount.rawValue):\(ssoAccountId)|\(subAccountId)|\(mode)|\(role)", showLoading: true)
        } else {
            CLIUtils.sendCommandToApp("\(CLICommand.assumeSubAccount.rawValue):\(ssoAccountId)|\(subAccountId)|\(mode)", showLoading: true)
        }
    }

}
