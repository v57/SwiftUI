#if os(Android)
import CSwiftUIAndroid
import Foundation
import UniformTypeIdentifiers
import _SwiftUICore

/// `fileImporter` / `fileExporter` / `FileDialogs`: the host shows the system's document picker and reports paths of the
/// app's own files back (`AndroidHost.Event.fileDialog`; FileDialogs.kt says how they relate to the documents).
@MainActor
final class AndroidFileDialogs {
    private var pending: [String: @MainActor ([URL]?) -> Void] = [:]
    private var nextID = 1

    func present(_ request: FileDialogRequest, host: sui_ref, completion: @escaping @MainActor ([URL]?) -> Void) {
        let types = request.contentTypes.compactMap { UTType($0) }
        // Android gives apps no paths of folders.
        if !types.isEmpty, types.allSatisfy({ $0.conforms(to: .directory) }) { return completion(nil) }
        let id = String(nextID)
        nextID += 1
        pending[id] = completion
        var name = request.defaultFilename ?? "Untitled"
        if request.kind == .save, (name as NSString).pathExtension.isEmpty, let ext = types.first?.preferredFilenameExtension {
            name += "." + ext
        }
        let fields = [id, request.kind == .save ? "save" : "open", request.allowsMultipleSelection ? "1" : "0", name,
                      Self.mimeTypes(types).joined(separator: ";")]
        if AndroidPlatform.call(host, .fileDialog, fields.joined(separator: "\u{1F}")) == nil { complete(id: id, paths: nil) }
    }

    /// What the picker can filter by. Providers know few other types (a Markdown file or a key is often plain
    /// "application/octet-stream"), so a request with any of those shows every file.
    private static func mimeTypes(_ types: [UTType]) -> [String] {
        var result: [String] = []
        for type in types {
            if type.conforms(to: .image) { result.append("image/*") }
            else if type.conforms(to: .audio) { result.append("audio/*") }
            else if type.conforms(to: .movie) { result.append("video/*") }
            else if type.conforms(to: .pdf) { result.append("application/pdf") }
            else { return [] }
        }
        return result
    }

    /// `text`: the request's id and the paths, a line each; only the id when cancelled.
    func complete(_ text: String) {
        let lines = text.split(separator: "\n").map(String.init)
        guard let id = lines.first else { return }
        complete(id: id, paths: lines.count > 1 ? Array(lines.dropFirst()) : nil)
    }

    private func complete(id: String, paths: [String]?) {
        pending.removeValue(forKey: id)?(paths.map { $0.map { URL(fileURLWithPath: $0) } })
    }
}
#endif
