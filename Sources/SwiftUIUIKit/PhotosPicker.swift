#if os(iOS) && canImport(PhotosUI)
import CoreTransferable
@preconcurrency import PhotosUI
import UIKit
import UniformTypeIdentifiers
import _SwiftUICore

// `PhotosPicker` lives in Apple's SwiftUI overlay of PhotosUI, over Apple's own views; this one opens the same picker.

/// A photo or video picked from the library, loaded when asked for.
public struct PhotosPickerItem: Hashable, @unchecked Sendable {
    /// Set when the picker was given a photo library
    public let itemIdentifier: String?
    public let supportedContentTypes: [UTType]
    private let provider: NSItemProvider

    public init(itemIdentifier: String) {
        self.itemIdentifier = itemIdentifier
        supportedContentTypes = []
        provider = NSItemProvider()
    }

    fileprivate init(_ result: PHPickerResult) {
        itemIdentifier = result.assetIdentifier
        supportedContentTypes = result.itemProvider.registeredTypeIdentifiers.compactMap { UTType($0) }
        provider = result.itemProvider
    }

    public func loadTransferable<T: Transferable & Sendable>(type: T.Type) async throws -> T? {
        try await withCheckedThrowingContinuation { continuation in
            _ = loadTransferable(type: type) { continuation.resume(with: $0) }
        }
    }

    @discardableResult
    public func loadTransferable<T: Transferable & Sendable>(type: T.Type, completionHandler: @escaping @Sendable (Result<T?, any Error>) -> Void) -> Progress {
        provider.loadTransferable(type: type) { result in completionHandler(result.map { $0 }) }
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        if let id = lhs.itemIdentifier, let other = rhs.itemIdentifier { return id == other }
        return lhs.provider === rhs.provider
    }

    public func hash(into hasher: inout Hasher) {
        if let itemIdentifier { hasher.combine(itemIdentifier) } else { hasher.combine(ObjectIdentifier(provider)) }
    }
}

public typealias PhotosPickerSelectionBehavior = PHPickerConfiguration.Selection

/// A button that opens the photo library.
public struct PhotosPicker<Label: View>: View {
    private let configuration: PHPickerConfiguration
    private let pick: @MainActor ([PhotosPickerItem]) -> Void
    private let label: Label

    public init(
        selection: Binding<[PhotosPickerItem]>, maxSelectionCount: Int? = nil, selectionBehavior: PhotosPickerSelectionBehavior = .default,
        matching filter: PHPickerFilter? = nil, preferredItemEncoding: PHPickerConfiguration.AssetRepresentationMode = .automatic,
        @ViewBuilder label: () -> Label
    ) {
        var configuration = PHPickerConfiguration()
        configuration.selectionLimit = maxSelectionCount ?? 0
        configuration.selection = selectionBehavior
        configuration.filter = filter
        configuration.preferredAssetRepresentationMode = preferredItemEncoding
        self.configuration = configuration
        pick = { selection.wrappedValue = $0 }
        self.label = label()
    }

    public init(
        selection: Binding<PhotosPickerItem?>, matching filter: PHPickerFilter? = nil,
        preferredItemEncoding: PHPickerConfiguration.AssetRepresentationMode = .automatic, @ViewBuilder label: () -> Label
    ) {
        var configuration = PHPickerConfiguration()
        configuration.filter = filter
        configuration.preferredAssetRepresentationMode = preferredItemEncoding
        self.configuration = configuration
        pick = { selection.wrappedValue = $0.first }
        self.label = label()
    }

    public var body: some View {
        Button { PhotosPickerPresenter.present(configuration, pick: pick) } label: { label }
    }
}

extension PhotosPicker where Label == Text {
    public init(_ title: LocalizedStringKey, selection: Binding<[PhotosPickerItem]>, maxSelectionCount: Int? = nil, matching filter: PHPickerFilter? = nil) {
        self.init(selection: selection, maxSelectionCount: maxSelectionCount, matching: filter) { Text(title) }
    }

    public init(_ title: LocalizedStringKey, selection: Binding<PhotosPickerItem?>, matching filter: PHPickerFilter? = nil) {
        self.init(selection: selection, matching: filter) { Text(title) }
    }
}

@MainActor
private final class PhotosPickerPresenter: NSObject, PHPickerViewControllerDelegate {
    private let pick: @MainActor ([PhotosPickerItem]) -> Void
    /// The picker's delegate is weak: kept while it shows
    private static var current: PhotosPickerPresenter?

    private init(pick: @escaping @MainActor ([PhotosPickerItem]) -> Void) { self.pick = pick }

    static func present(_ configuration: PHPickerConfiguration, pick: @escaping @MainActor ([PhotosPickerItem]) -> Void) {
        let windows = (UIKitApplication.shared?.connectedScenes ?? []).compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        guard let presenter = (windows.first(where: \.isKeyWindow) ?? windows.first)?.rootViewController?.view.topViewController else { return }
        let picker = PHPickerViewController(configuration: configuration)
        let delegate = PhotosPickerPresenter(pick: pick)
        current = delegate
        picker.delegate = delegate
        presenter.present(picker, animated: true)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        Self.current = nil
        // Cancelling picks nothing and keeps what was picked.
        if !results.isEmpty { pick(results.map(PhotosPickerItem.init)) }
    }
}
#endif
