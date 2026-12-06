// ==============================================================================
// PUSH - Proactive Update Scheduling Helper
//
// Developer: Sebastian Santos
// Copyright (c) 2026 Sebastian Santos. All rights reserved.
//
// Component: PlatformParsing.swift
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
// ==============================================================================

// PlatformParsing.swift — pure parsers for macOS command output.
// Foundation only, so they are covered by tests with recorded sample output.

import Foundation

enum PlatformParsing {
    /// `ioreg -rd1 -c IOPlatformExpertDevice` → "IOPlatformSerialNumber" = "C02XXXXX"
    static func serialNumber(fromIORegistry output: String) -> String? {
        for line in output.components(separatedBy: .newlines) where line.contains("\"IOPlatformSerialNumber\"") {
            let parts = line.components(separatedBy: "\"")
            // ["  |   ", "IOPlatformSerialNumber", " = ", "<serial>", ""]
            if parts.count >= 4 {
                let serial = parts[3].trimmingCharacters(in: .whitespaces)
                return CredentialValidation.isPlausibleSerial(serial) ? serial : nil
            }
        }
        return nil
    }
}
