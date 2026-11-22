import Foundation
import Testing
@testable import _SwiftUICore

@MainActor
@Suite(.serialized)
struct LaunchFilesTests {
    /// A handler as `onOpenURL` registers one, collecting what it is given.
    @MainActor final class Received {
        var urls: [URL] = []
        let token = _OpenURLToken()
        init() { token.action = { [unowned self] in urls.append($0) } }
    }

    func temporaryFile() throws -> String {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("launch-\(UUID().uuidString).md").path
        try Data("# Note".utf8).write(to: URL(fileURLWithPath: path))
        return path
    }

    func waitFor(_ condition: () -> Bool) async {
        for _ in 0..<100 where !condition() { try? await Task.sleep(for: .milliseconds(20)) }
    }

    @Test func pathsAndFileURLsGoToTheHandlersButOptionsDont() async throws {
        let file = try temporaryFile()
        defer { try? FileManager.default.removeItem(atPath: file) }
        let received = Received()
        AppRuntime.urlHandlers.append(received.token)
        defer { AppRuntime.urlHandlers.removeAll { $0 === received.token } }

        // The WinUI host's own options and their values, a missing path, the file and a file URL.
        AppRuntime.openLaunchFiles(["--script", file, "--log", "/tmp/x.log", "/no/such/file.md", file, "file:///tmp/a.md"])
        await waitFor { received.urls.count == 2 }
        #expect(received.urls == [URL(fileURLWithPath: file).standardizedFileURL, URL(string: "file:///tmp/a.md")!])
    }

    @Test func waitsForAWindowToHandleThem() async throws {
        let file = try temporaryFile()
        defer { try? FileManager.default.removeItem(atPath: file) }
        let received = Received()
        // Before any view registered a handler (the WinUI host builds the launch window after the app starts).
        AppRuntime.openLaunchFiles([file])
        try await Task.sleep(for: .milliseconds(150))
        AppRuntime.urlHandlers.append(received.token)
        defer { AppRuntime.urlHandlers.removeAll { $0 === received.token } }
        await waitFor { !received.urls.isEmpty }
        #expect(received.urls == [URL(fileURLWithPath: file).standardizedFileURL])
    }
}
