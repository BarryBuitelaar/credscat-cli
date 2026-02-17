////
////  utils.swift
////  credscat
////
////  Created by Barry Buitelaar on 02/04/2025.
////
//

import Foundation
import Darwin

enum CLIUtils {
    private static var spinnerTimer: DispatchSourceTimer?
    private static var spinnerIndex: Int = 0
    private static let spinnerFrames = ["|", "/", "-", "\\"]

    static func startLoadingIndicator(_ message: String = "Loading") {
        stopLoadingIndicator()
        spinnerIndex = 0

        print("\(message)... ", terminator: "")
        fflush(stdout)

        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInitiated))
        timer.schedule(deadline: .now(), repeating: .milliseconds(100))
        timer.setEventHandler {
            let frame = spinnerFrames[spinnerIndex % spinnerFrames.count]
            spinnerIndex += 1
            fputs("\r\(message)... \(frame)", stdout)
            fflush(stdout)
        }
        spinnerTimer = timer
        timer.resume()
    }

    static func stopLoadingIndicator() {
        if let timer = spinnerTimer {
            timer.cancel()
            spinnerTimer = nil
            fputs("\r\u{001B}[2K", stdout)
            fflush(stdout)
        }
    }

    static func copyToClipboard(_ text: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pbcopy")
        let input = Pipe()
        process.standardInput = input
        do {
            try process.run()
            input.fileHandleForWriting.write(Data(text.utf8))
            input.fileHandleForWriting.closeFile()
            process.waitUntilExit()
        } catch {
            return
        }
    }

    static func sendCommandToApp(_ command: String, showLoading: Bool = true) {
        if showLoading {
            startLoadingIndicator()
        }
        DistributedNotificationCenter.default().postNotificationName(
            NSNotification.Name("CredsCatCLICommand"),
            object: nil,
            userInfo: ["command": command],
            deliverImmediately: true
        )
    }

    static func clearConsole() {
        print("\u{001B}[H\u{001B}[J")
    }

    static func interactiveSelect(title: String, options: [String]) -> Int {
        var currentSelection = 0

        while true {
            clearConsole()
            print(title)

            for (index, option) in options.enumerated() {
                if index == currentSelection {
                    print("\u{001B}[48;5;69m\(option)\u{001B}[0m")
                } else {
                    print(option)
                }
            }

            let key = readKey()
            switch key {
            case "\u{1b}[A":
                currentSelection = (currentSelection > 0) ? currentSelection - 1 : options.count - 1
            case "\u{1b}[B":
                currentSelection = (currentSelection < options.count - 1) ? currentSelection + 1 : 0
            case "\r", "\n":
                return currentSelection
            default:
                break
            }
        }
    }

    static func readKey() -> String {
        let fd = STDIN_FILENO
        var oldt = termios()
        tcgetattr(fd, &oldt)

        var newt = oldt
        newt.c_lflag &= ~UInt(ECHO | ICANON)
        newt.c_cc.0 = 1
        newt.c_cc.1 = 1
        tcsetattr(fd, TCSANOW, &newt)

        let key = readCharacter()
        tcsetattr(fd, TCSANOW, &oldt)
        return key
    }

    static func readCharacter() -> String {
        var buf = [UInt8](repeating: 0, count: 1)
        let bytesRead = read(STDIN_FILENO, &buf, 1)

        if bytesRead > 0 {
            let firstByte = buf[0]

            if firstByte == 27 {
                var arrowBuf = [UInt8](repeating: 0, count: 2)
                let _ = read(STDIN_FILENO, &arrowBuf, 2)
                if arrowBuf == [91, 65] {
                    return "\u{1b}[A"
                } else if arrowBuf == [91, 66] {
                    return "\u{1b}[B"
                }
            }

            return String(bytes: buf, encoding: .utf8) ?? ""
        } else {
            return ""
        }
    }
}
