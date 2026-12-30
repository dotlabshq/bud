import Foundation

/// A permission request from Claude Code's `PermissionRequest` hook.
/// The command text is never written to disk or logs.
struct PermissionRequest: Equatable, Identifiable {
    enum Decision { case allow, deny }

    let id: UUID
    var sessionId: String           // "claude:<session>"
    var project: String
    /// The text shown in the drop: the whole command or address.
    var text: String
    /// Does the text describe the whole request? If not, it cannot be approved from the drop, only opened in Claude.
    var isReviewable: Bool

    /// Tools answered with a choice or text; ✓ / ✕ cannot answer them.
    private static let questions: Set<String> = ["AskUserQuestion", "ExitPlanMode"]

    static func parse(_ data: Data) -> PermissionRequest? {
        guard let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              j["hook_event_name"] as? String == "PermissionRequest",
              let session = j["session_id"] as? String, let tool = j["tool_name"] as? String, !questions.contains(tool) else { return nil }
        let input = j["tool_input"] as? [String: Any] ?? [:]
        let project = (j["cwd"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Claude Code"
        var text = tool, reviewable = false
        switch tool {
        case "Bash":
            text = input["command"] as? String ?? ""
            // A request to turn the sandbox off would not be visible in the drop
            reviewable = input["dangerouslyDisableSandbox"] as? Bool != true
        case "WebFetch":
            text = input["url"] as? String ?? ""
            reviewable = true
        default:
            // The content of an edit or an MCP call does not fit in the drop
            if let path = (input["file_path"] ?? input["notebook_path"]) as? String {
                text = "\(tool) · \(URL(fileURLWithPath: path).lastPathComponent)"
            }
        }
        return PermissionRequest(id: UUID(), sessionId: "claude:\(session)", project: project,
                                 text: isPlain(text) ? text : text.components(separatedBy: .newlines).first.map { "\($0) …" } ?? tool,
                                 isReviewable: reviewable && isPlain(text))
    }

    /// Text that is empty, spans lines or has hidden characters cannot be shown as it is.
    private static func isPlain(_ s: String) -> Bool {
        !s.trimmingCharacters(in: .whitespaces).isEmpty && s.unicodeScalars.allSatisfy {
            switch $0.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .surrogate, .unassigned: return false
            case .spaceSeparator: return $0 == " "
            default: return true
            }
        } && !s.contains("    ")        // no pushing text out of sight with long runs of spaces
    }

    /// What the hook writes to stdout. The command is never changed and no permanent rule is added.
    static func response(_ d: Decision) -> String {
        switch d {
        case .allow: return #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}"#
        case .deny: return #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"The user denied this from Bud."}}}"#
        }
    }
}
