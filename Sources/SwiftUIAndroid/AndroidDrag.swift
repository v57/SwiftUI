#if os(Android)
import Foundation
import CSwiftUIAndroid
import SwiftUIPortability
import UniformTypeIdentifiers
import _SwiftUICore

/// Drags within the app, from other apps and to them. The window finds which drop targets are under the finger
/// (DragAndDrop.kt); what is dragged stays here, as item providers.
extension AndroidHost {
    /// Whether `event` was one of a drag.
    func dragEvent(_ event: Event, node id: Int32, accepted: Bool, text: String) -> Bool {
        switch event {
        case .dragStarted:
            guard let provider = backend.node(for: id)?.actions.dragItem?() as? NSItemProvider else { return true }
            // Started before the app shows it: the picture under the finger is the view as it was.
            let lines = ["\(id)"] + Self.shared(provider)
            guard AndroidPlatform.call(view, .startDrag, lines.joined(separator: "\n")) != nil else {
                DragSessions.update(.ended(.cancel))
                return true
            }
            // The menu the same press had opened.
            if accepted { _ = graph.dismissTopPresentation() }
            DragSessions.items = [provider]
            DragSessions.update(.active)
        case .dragEntered:
            DragSessions.items = text.split(separator: "\n").map { Self.placeholder(mimeType: String($0)) }
        case .dragMoved:
            if let target = target(text) {
                enter(target)
                target.actions.dropUpdated?(target.point)
            } else {
                enter(nil)
            }
            DragSessions.update(.active)
        case .dropped:
            // The targets, then what another app dropped.
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            let items = lines.dropFirst().compactMap(Self.provider)
            if !items.isEmpty { DragSessions.items = items }
            if let target = target(lines.first ?? "") {
                enter(target)
                let actions = target.actions
                dropTarget = nil
                _ = actions.drop?(DragSessions.items, target.point)
                actions.dropTargeted?(false)
            } else {
                enter(nil)
            }
            DragSessions.items = []
        case .dragEnded:
            enter(nil)
            DragSessions.items = []
            DragSessions.update(.ended(accepted ? .move : .cancel))
        default:
            return false
        }
        return true
    }

    struct DropTarget {
        let id: Int32
        let point: CGPoint
        let actions: RenderActions
    }

    /// The innermost of "node,x,y;…" that takes what is dragged.
    private func target(_ candidates: String) -> DropTarget? {
        for candidate in candidates.split(separator: ";") {
            let parts = candidate.split(separator: ",")
            guard parts.count == 3, let id = Int32(parts[0]), let x = Double(parts[1]), let y = Double(parts[2]),
                  let actions = backend.node(for: id)?.actions else { continue }
            let takes = DragSessions.items.contains { item in
                guard let provider = item as? NSItemProvider else { return false }
                return actions.dropTypes.contains { provider.hasItemConformingToTypeIdentifier($0) }
            }
            if takes { return DropTarget(id: id, point: CGPoint(x: x, y: y), actions: actions) }
        }
        return nil
    }

    private func enter(_ target: DropTarget?) {
        if dropTarget?.id != target?.id {
            // Where it was when it left.
            if let old = dropTarget, let actions = backend.node(for: old.id)?.actions {
                DragSessions.location = old.point
                actions.dropTargeted?(false)
            }
            if let target {
                DragSessions.location = target.point
                target.actions.dropTargeted?(true)
            }
        }
        dropTarget = target
    }

    // MARK: Other apps

    /// What another app can take of a drag from this one: its files, links or text.
    private static func shared(_ provider: NSItemProvider) -> [String] {
        final class Box: @unchecked Sendable { var data: Data? }
        for type in [UTType.fileURL, .url, .utf8PlainText] where provider.hasItemConformingToTypeIdentifier(type.identifier) {
            let box = Box()
            provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in box.data = data }
            // Only what is there at once: a drag can't wait.
            guard let data = box.data, let string = String(data: data, encoding: .utf8), !string.isEmpty else { continue }
            if type == .fileURL { return [string] }
            return [(type == .url ? "url:" : "text:") + (string.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")]
        }
        return []
    }

    /// Another app's drag before the drop: only its types are known.
    private static func placeholder(mimeType: String) -> NSItemProvider {
        let provider = NSItemProvider()
        var types: [String] = []
        if mimeType == "text/uri-list" {
            types = [UTType.url.identifier]
        } else {
            if mimeType.hasPrefix("text/") { types = [UTType.utf8PlainText.identifier, UTType.plainText.identifier] }
            types += [UTType.fileURL.identifier] + Self.types(of: UTType(mimeType: mimeType))
        }
        for type in types {
            provider.registerDataRepresentation(forTypeIdentifier: type, visibility: .all) { completion in
                completion(nil, CocoaError(.fileReadUnknown))
                return nil
            }
        }
        return provider
    }

    /// A type and the kinds it is one of that drop targets ask for.
    private static func types(of type: UTType?) -> [String] {
        guard let type else { return [UTType.data.identifier, UTType.item.identifier] }
        let kinds = [UTType.image, .movie, .audio, .text, .data, .item].filter { $0 != type && type.conforms(to: $0) }
        return ([type] + kinds).map(\.identifier)
    }

    private static func provider(_ line: String) -> NSItemProvider? {
        if line.hasPrefix("text:") {
            let text = String(line.dropFirst(5)).removingPercentEncoding ?? ""
            // A dragged link comes as its text.
            if let url = URL(string: text), let scheme = url.scheme, ["http", "https"].contains(scheme) {
                let provider = NSItemProvider(object: url)
                provider.registerObject(text, visibility: .all)
                return provider
            }
            return NSItemProvider(object: text)
        }
        guard let url = URL(string: line), url.isFileURL else { return nil }
        let provider = NSItemProvider(object: url)
        provider.suggestedName = url.lastPathComponent
        for type in types(of: UTType(filenameExtension: url.pathExtension)) {
            provider.registerDataRepresentation(forTypeIdentifier: type, visibility: .all) { completion in
                do { completion(try Data(contentsOf: url), nil) } catch { completion(nil, error) }
                return nil
            }
        }
        return provider
    }
}
#endif
