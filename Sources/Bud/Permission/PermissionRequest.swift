import Foundation

/// Claude Code'un `PermissionRequest` hook'undan gelen izin isteği.
/// Komut metni diske ya da günlüğe yazılmaz.
struct PermissionRequest: Equatable, Identifiable {
    enum Decision { case allow, deny }

    let id: UUID
    var sessionId: String           // "claude:<oturum>"
    var project: String
    /// Damlada gösterilecek metin: komutun ya da adresin tamamı.
    var text: String
    /// Metin isteğin tamamını anlatıyor mu? Değilse damladan onaylanamaz, yalnızca Claude'da açılır.
    var isReviewable: Bool

    /// Yanıtı seçim ya da metin olan araçlar; ✓ / ✕ ile yanıtlanamaz.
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
            // Korumalı alanı kapatma isteği damlada görünmezdi
            reviewable = input["dangerouslyDisableSandbox"] as? Bool != true
        case "WebFetch":
            text = input["url"] as? String ?? ""
            reviewable = true
        default:
            // Düzenlemenin ya da MCP çağrısının içeriği damlaya sığmaz
            if let path = (input["file_path"] ?? input["notebook_path"]) as? String {
                text = "\(tool) · \(URL(fileURLWithPath: path).lastPathComponent)"
            }
        }
        return PermissionRequest(id: UUID(), sessionId: "claude:\(session)", project: project,
                                 text: isPlain(text) ? text : text.components(separatedBy: .newlines).first.map { "\($0) …" } ?? tool,
                                 isReviewable: reviewable && isPlain(text))
    }

    /// Boş, çok satırlı ya da gizli karakter içeren metin olduğu gibi gösterilemez.
    private static func isPlain(_ s: String) -> Bool {
        !s.trimmingCharacters(in: .whitespaces).isEmpty && s.unicodeScalars.allSatisfy {
            switch $0.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .surrogate, .unassigned: return false
            case .spaceSeparator: return $0 == " "
            default: return true
            }
        } && !s.contains("    ")        // uzun boşlukla metni ekrandan itme
    }

    /// Hook'un stdout'una yazılacak yanıt. Komut değiştirilmez, kalıcı izin eklenmez.
    static func response(_ d: Decision) -> String {
        switch d {
        case .allow: return #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}"#
        case .deny: return #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"Kullanıcı Bud'dan reddetti."}}}"#
        }
    }
}
