//
//  helpers.swift
//  credscat
//
//  Created by Barry Buitelaar on 16/02/2026.
//

import Foundation

extension CredsCatCLI {
    struct ParsedSubAccountMatch {
        let ssoAccountId: String
        let subAccountId: String
        let role: String
        let row: String
    }

    static func parseSubAccountMatchRow(_ selectedRow: String) -> ParsedSubAccountMatch? {
        let delimiter = " - "
        guard let range = selectedRow.range(of: delimiter, options: String.CompareOptions.backwards) else {
            return nil
        }

        let remainder = String(selectedRow[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let bracketStart = remainder.firstIndex(of: "[") else {
            return nil
        }

        let subAccountId = String(remainder[..<bracketStart]).trimmingCharacters(in: .whitespacesAndNewlines)
        let meta = String(remainder[bracketStart...]).trimmingCharacters(in: .whitespacesAndNewlines)

        guard let ssoRange = meta.range(of: "sso:") else {
            return nil
        }
        guard let roleRange = meta.range(of: "role:") else {
            return nil
        }

        let ssoIdStart = ssoRange.upperBound
        let ssoIdEnd = roleRange.lowerBound
        let ssoAccountId = String(meta[ssoIdStart..<ssoIdEnd]).trimmingCharacters(in: .whitespacesAndNewlines)

        let roleStart = roleRange.upperBound
        let roleEnd = meta.firstIndex(of: "]") ?? meta.endIndex
        let role = String(meta[roleStart..<roleEnd]).trimmingCharacters(in: .whitespacesAndNewlines)

        if ssoAccountId.isEmpty || subAccountId.isEmpty {
            return nil
        }

        return ParsedSubAccountMatch(
            ssoAccountId: ssoAccountId,
            subAccountId: subAccountId,
            role: role,
            row: selectedRow
        )
    }

    static func parseArgs(_ args: ArraySlice<String>) -> ParsedArgs? {
        guard let first = args.first else { return nil }
        let command = (first == "help") ? "--help" : first

        var accountName: String?
        var refresh: Bool = false
        var role: String?
        var iterator = args.dropFirst().makeIterator()
        while let arg = iterator.next() {
            if arg == "--help" || arg == "-h" {
                // Keep parsing simple: treat help as a command, and let main() handle printing.
                continue
            }

            if arg == "--account" {
                if let value = iterator.next(), !value.isEmpty {
                    accountName = value
                }
                continue
            }

            if arg == "--refresh" {
                refresh = true
                continue
            }

            if arg == "--role" {
                if let value = iterator.next(), !value.isEmpty {
                    role = value
                }
                continue
            }

            if arg.hasPrefix("--role=") {
                let value = String(arg.dropFirst("--role=".count))
                if !value.isEmpty {
                    role = value
                }
                continue
            }

            if arg.hasPrefix("--account=") {
                let value = String(arg.dropFirst("--account=".count))
                if !value.isEmpty {
                    accountName = value
                }
                continue
            }
        }

        return ParsedArgs(
            command: command,
            accountName: accountName,
            refresh: refresh,
            role: role
        )
    }

    static func configureOptionalExport(accountId: String, mode: String) {
        if mode != "profile" {
            shouldExportAfterAssume = false
            pendingExportSubAccountId = nil
            return
        }

        let exportIndex = CLIUtils.interactiveSelect(
            title: promptExportCredentialsTitle,
            options: promptYesNoOptions
        )
        shouldExportAfterAssume = (exportIndex == 1)
        pendingExportSubAccountId = accountId

        if shouldExportAfterAssume {
            let applyIndex = CLIUtils.interactiveSelect(
                title: promptApplyCredentialsTitle,
                options: promptApplyCredentialsOptions
            )
            exportApplyMode = (applyIndex == 0) ? .openShell : .copySource
        }
    }

    static func performSubAccountAction(
        ssoAccountId: String,
        subAccountId: String,
        role: String,
        forcedAction: SubAccountAction? = nil
    ) {
        let actionIndex: Int
        if let forcedAction {
            switch forcedAction {
            case .openConsole:
                actionIndex = 0
            case .exportCredentials:
                actionIndex = 1
            }
        } else {
            actionIndex = CLIUtils.interactiveSelect(
                title: promptChooseActionTitle,
                options: promptChooseActionOptionsSubAccount
            )
        }

        if actionIndex == 0 {
            listAccountsMode = .awaitingFollowup
            pendingFollowupCommand = .openAWSConsole
            CLIUtils.sendCommandToApp(
                "\(CLICommand.openAWSConsole.rawValue):\(ssoAccountId)|\(subAccountId)|\(role)",
                showLoading: true
            )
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
        CLIUtils.sendCommandToApp(
            "\(CLICommand.assumeSubAccount.rawValue):\(ssoAccountId)|\(subAccountId)|\(mode)|\(role)",
            showLoading: true
        )
    }

    static func handleExportSubAccountResponse(_ result: String) {
        guard let subAccountId = pendingExportSubAccountId, !subAccountId.isEmpty else {
            print(result)
            exit(0)
        }

        let fileName = "credscat_env_\(subAccountId).sh"
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        let data = (result.hasSuffix("\n") ? result : (result + "\n")).data(using: .utf8) ?? Data()
        do {
            try data.write(to: fileURL, options: [.atomic])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        } catch {
            print(result)
            exit(0)
        }

        let sourceCommand = "source \(fileURL.path)"
        if exportApplyMode == .openShell {
            listAccountsMode = .awaitingFollowup
            pendingFollowupCommand = .openShellWithCredentials
            CLIUtils.sendCommandToApp("\(CLICommand.openShellWithCredentials.rawValue):\(subAccountId)", showLoading: true)
            return
        } else {
            CLIUtils.copyToClipboard(sourceCommand)
            print(sourceCommand)
            print("Paste into your terminal (Cmd+V) and press Enter to apply the credentials.")
            exit(0)
        }
    }
}

