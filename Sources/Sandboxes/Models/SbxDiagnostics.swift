import Foundation

/// The results of `sbx diagnose --json`, which checks the installation,
/// platform, storage and connection to the daemon.
struct SbxDiagnostics: Sendable {
    struct Check: Identifiable, Sendable {
        enum Status: String, Sendable {
            case pass, warn, fail, skip
        }

        /// The check's position in the report, so checks stay distinct when
        /// an older sbx gives them no `checkID`.
        let id: Int
        /// sbx's stable ID for the check, such as "daemon" or "disk-space".
        /// sbx v0.54.0 and later include it; older versions don't.
        let checkID: String?
        /// Such as "Socket" or "Disk space". Display text that can change
        /// between sbx versions.
        let name: String
        let status: Status
        /// A short result, such as "responsive" or "51 GiB free".
        let message: String
        /// More about the result, such as a path. May be empty.
        let detail: String
        /// What to do about a warning or failure. May be empty.
        let hint: String

        /// The command that fixes this check when it hasn't passed, if the
        /// app can run one: starting the daemon, or signing in to Docker.
        var fix: SbxCommandRun.Kind? {
            guard status == .fail || status == .warn else { return nil }
            if matches(id: "daemon", name: "daemon") { return .startDaemon }
            if matches(id: "authentication", name: "authentication") { return .signIn }
            return nil
        }

        /// Whether this is the warning that a newer sbx is available, which
        /// sbx reports on its "Binary version" check.
        var isUpgradeWarning: Bool {
            status == .warn && matches(id: "binary-version", name: "binary version")
        }

        /// Matches by `checkID`, which sbx says to rely on, and falls back to
        /// the lowercased display name for sbx versions older than v0.54.0.
        private func matches(id expectedID: String, name expectedName: String) -> Bool {
            if let checkID { return checkID.lowercased() == expectedID }
            return name.lowercased() == expectedName
        }
    }

    let checks: [Check]

    var failures: [Check] { checks.filter { $0.status == .fail } }
    var warnings: [Check] { checks.filter { $0.status == .warn } }

    func count(_ status: Check.Status) -> Int {
        checks.filter { $0.status == status }.count
    }

    static let arguments = ["diagnose", "--json"]

    /// Runs the checks. sbx exits with an error when a check fails, so the
    /// output is parsed whatever the exit code.
    static func run() async throws -> SbxDiagnostics {
        let result = try await SbxCLI.run(arguments)
        do {
            return try parse(result.output)
        } catch {
            guard result.succeeded else {
                throw SbxError.commandFailed(arguments: arguments, exitCode: result.exitCode, output: result.output)
            }
            throw error
        }
    }

    static func parse(_ output: String) throws -> SbxDiagnostics {
        // Skip anything printed before the JSON, such as a notice on stderr.
        guard let start = output.firstIndex(of: "{"), let end = output.lastIndex(of: "}") else {
            throw ParseError()
        }
        let report = try JSONDecoder().decode(Report.self, from: Data(output[start...end].utf8))
        guard !report.checks.isEmpty else { throw ParseError() }
        return SbxDiagnostics(
            checks: report.checks.enumerated().map { index, check in
                Check(
                    id: index,
                    checkID: check.id,
                    name: check.name,
                    status: Check.Status(rawValue: check.status.lowercased()) ?? .warn,
                    message: check.message ?? "",
                    detail: check.detail ?? "",
                    hint: check.hint ?? ""
                )
            }
        )
    }

    struct ParseError: LocalizedError {
        var errorDescription: String? {
            "sbx diagnose didn't return results Sandboxes understands. Run “sbx diagnose” in Terminal to see them."
        }
    }

    private struct Report: Decodable {
        let checks: [RawCheck]
    }

    private struct RawCheck: Decodable {
        let id: String?
        let name: String
        let status: String
        let message: String?
        let detail: String?
        let hint: String?

        private enum CodingKeys: String, CodingKey {
            case id, name, status, message, detail, hint
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            // Older sbx has no `id`. Ignore one that isn't a non-empty string
            // rather than failing the whole report.
            let id = try? container.decodeIfPresent(String.self, forKey: .id)
            self.id = id?.isEmpty == false ? id : nil
            name = try container.decode(String.self, forKey: .name)
            status = try container.decode(String.self, forKey: .status)
            message = try container.decodeIfPresent(String.self, forKey: .message)
            detail = try container.decodeIfPresent(String.self, forKey: .detail)
            hint = try container.decodeIfPresent(String.self, forKey: .hint)
        }
    }
}
