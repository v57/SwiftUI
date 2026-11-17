import Foundation
import Testing
@testable import _SwiftUICore
import SwiftUIHeadless

@MainActor
@Suite(.serialized)
struct TextLocalizationTests {
    private func resolved(_ text: Text) -> ResolvedText { text.resolve(in: EnvironmentValues()) }

    @Test func interpolationBuildsFormatKeys() {
        let name = "Ana"
        let key: LocalizedStringKey = "Hello \(name), you have \(3) new · 100%"
        #expect(key.key == "Hello %@, you have %lld new · 100%%")
        #expect(Text(key).plainString == "Hello Ana, you have 3 new · 100%")
        #expect(Text("Pi is \(3.14159, specifier: "%.2f")").plainString == "Pi is 3.14")
        // Non-interpolated keys are not format strings.
        #expect(Text("50% off").plainString == "50% off")
    }

    @Test func literalKeysParseInlineMarkdown() {
        let text = resolved(Text("Hello **World** and *you*"))
        #expect(text.string == "Hello World and you")
        let bold = text.effectiveRuns.first { $0.string == "World" }
        let italic = text.effectiveRuns.first { $0.string == "you" }
        #expect(bold?.font.weight == .bold)
        #expect(italic?.font.italic == true)
        // Verbatim text and String values are not Markdown.
        let raw = "**raw**"
        #expect(Text(raw).plainString == "**raw**")
        #expect(Text(verbatim: "**raw**").plainString == "**raw**")
    }

    @Test func markdownLinksAreLinkRuns() {
        let text = resolved(Text("Read the [docs](https://example.com/docs)."))
        let link = text.effectiveRuns.first { $0.string == "docs" }
        #expect(link?.link == URL(string: "https://example.com/docs"))
        #expect(link?.color == Color.accentColor.resolve(in: EnvironmentValues()))
    }

    @Test func imagesAndTextInterpolateInline() {
        let text = resolved(Text("\(Image(systemName: "star.fill")) Favorites \(Text("now").bold())"))
        #expect(text.effectiveRuns.first?.image?.source == .system("star.fill"))
        #expect(text.effectiveRuns.contains { $0.string == "now" && $0.font.weight == .bold })
        #expect(Text("\(Image(systemName: "star")) Favorites").plainString == " Favorites")
    }

    @Test func keysAreTranslatedFromTheBundle() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("loc-\(UUID().uuidString).bundle")
        let lproj = root.appendingPathComponent("en.lproj")
        try FileManager.default.createDirectory(at: lproj, withIntermediateDirectories: true)
        try "\"Hello %@\" = \"Bonjour %@\";\n\"Plain\" = \"Simple\";\n".write(to: lproj.appendingPathComponent("Localizable.strings"), atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: root) }
        let bundle = try #require(Bundle(path: root.path))
        let name = "Ana"
        #expect(Text("Hello \(name)", bundle: bundle).plainString == "Bonjour Ana")
        #expect(Text("Plain", bundle: bundle).plainString == "Simple")
        #expect(Text("Missing", bundle: bundle).plainString == "Missing")
    }

    @Test func appLocalePicksItsLanguagesStrings() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("loc-\(UUID().uuidString).bundle")
        for (folder, strings) in [("en", "\"Plain\" = \"Simple\";\n\"Only English\" = \"English\";\n"),
                                  ("de", "\"Plain\" = \"Einfach\";\n"),
                                  ("pt-BR", "\"Plain\" = \"Simples\";\n")] {
            let lproj = root.appendingPathComponent("\(folder).lproj")
            try FileManager.default.createDirectory(at: lproj, withIntermediateDirectories: true)
            try strings.write(to: lproj.appendingPathComponent("Localizable.strings"), atomically: true, encoding: .utf8)
        }
        defer {
            _AppLocale.clear()
            try? FileManager.default.removeItem(at: root)
        }
        _AppLocale.set(identifier: "de_AT")
        #expect(_AppLocale.lprojNames == ["de-AT", "de_AT", "de"])
        let german = try #require(Bundle(path: root.path))
        #expect(Text("Plain", bundle: german).plainString == "Einfach")
        // A key its language lacks comes from the development language.
        #expect(Text("Only English", bundle: german).plainString == "English")
        #expect(_AppLocale.current.identifier == "de_AT")
        // Texts are looked up once per bundle (the app's language is set once, at launch): another copy.
        let copy = root.deletingPathExtension().appendingPathExtension("copy.bundle")
        try FileManager.default.copyItem(at: root, to: copy)
        defer { try? FileManager.default.removeItem(at: copy) }
        _AppLocale.set(identifier: "pt-BR")
        let portuguese = try #require(Bundle(path: copy.path))
        #expect(Text("Plain", bundle: portuguese).plainString == "Simples")
    }

    @Test func languagePacksAnswerTheMainBundleFirst() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pack-\(UUID().uuidString)")
        for (source, strings) in [("App", "\"Pack Hello %@\" = \"Hallo %@\";\n"),
                                  ("Kit", "\"Pack Hello %@\" = \"Kit %@\";\n\"Pack Cancel\" = \"Abbrechen\";\n")] {
            let lproj = root.appendingPathComponent("\(source)/de.lproj")
            try FileManager.default.createDirectory(at: lproj, withIntermediateDirectories: true)
            try strings.write(to: lproj.appendingPathComponent("Localizable.strings"), atomically: true, encoding: .utf8)
        }
        defer {
            _AppLocale._setPackBundles([])
            try? FileManager.default.removeItem(at: root)
        }
        let name = "Ana"
        #expect(Text("Pack Hello \(name)").plainString == "Pack Hello Ana")
        _AppLocale._setPackBundles(try ["App", "Kit"].map { try #require(Bundle(path: root.appendingPathComponent($0).path)) })
        // The first pack wins, a key only the second has comes from it, the rest from the bundle itself.
        #expect(Text("Pack Hello \(name)").plainString == "Hallo Ana")
        #expect(Text("Pack Cancel").plainString == "Abbrechen")
        #expect(Text("Pack Missing").plainString == "Pack Missing")
        // Packs answer only for the main bundle.
        let other = root.appendingPathComponent("Other.bundle")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        #expect(Text("Pack Cancel", bundle: try #require(Bundle(path: other.path))).plainString == "Pack Cancel")
        // Taking the packs away forgets what they answered.
        _AppLocale._setPackBundles([])
        #expect(Text("Pack Cancel").plainString == "Pack Cancel")
    }

    @Test func textViewRendersLocalizedRuns() {
        let host = TestHost(Text("Tap **here**"))
        #expect(host.texts.contains("Tap here"))
    }

    @Test func viewLevelTextModifiersReachTheText() {
        var env = EnvironmentValues()
        env.textCase = .uppercase
        env.lineSpacing = 4
        env.truncationMode = .middle
        env.minimumScaleFactor = 0.5
        env._textTracking = 2
        let text = Text("Header").resolve(in: env)
        #expect(text.string == "HEADER")
        #expect(text.lineSpacing == 4 && text.truncationMode == .middle && text.minimumScaleFactor == 0.5 && text.tracking == 2)
    }

    @Test func lineSpacingAndScaleFactorAffectLayout() {
        // Headless metrics: 13pt text is 6.5pt per character, 16pt per line.
        let host = TestHost(VStack(alignment: .leading, spacing: 0) {
            Text("aaaa bbbb").lineSpacing(5).frame(width: 40, alignment: .leading)
            Text("aaaaaaaaaaaaaaaaaaaa").lineLimit(1).minimumScaleFactor(0.5).frame(width: 100, alignment: .leading)
        })
        let first = host.view(withText: "aaaa bbbb")!
        #expect(abs(first.frame.height - (16 * 2 + 5)) < 0.01, "\(first.frame)")
        let scaled = host.view(withText: "aaaaaaaaaaaaaaaaaaaa")!
        // 20 chars × 6.5 = 130 > 100: the font shrinks to fit 100 (factor 100/130).
        #expect(scaled.frame.width == 100)
        #expect(scaled.frame.height < 16)
    }
}

/// The portable inline-Markdown parser (used where Foundation can't parse Markdown).
@Suite struct InlineMarkdownTests {
    @Test func stylesLinksAndEscapes() {
        let runs = InlineMarkdown.parse("Hello **World** and *you*, `x*y`, ~~old~~ [docs](https://example.com) \\*lit\\* snake_case")
        #expect(runs.map(\.text).joined() == "Hello World and you, x*y, old docs *lit* snake_case")
        #expect(runs.first { $0.text == "World" }?.style == .bold)
        #expect(runs.first { $0.text == "you" }?.style == .italic)
        #expect(runs.first { $0.text == "x*y" }?.style == .code)
        #expect(runs.first { $0.text == "old" }?.style == .strikethrough)
        #expect(runs.first { $0.text == "docs" }?.link == URL(string: "https://example.com"))
        let nested = InlineMarkdown.parse("**bold *both***")
        #expect(nested.first { $0.text == "both" }?.style == [.bold, .italic])
        #expect(InlineMarkdown.parse("2 * 3 * 4").map(\.text).joined() == "2 * 3 * 4")
    }

    /// Keys made by plain interpolation are filled in without `String(format:)`, with the same
    /// result; anything else still goes through Foundation.
    @Test func simpleKeysFormatLikeFoundation() {
        let cases: [(String, [CVarArg])] = [
            ("%@ has %lld changes, %llu left", ["main", Int64(-12), UInt64(7)]),
            ("100%% of %@", ["tests"]),
            ("plain", []),
            ("%@%@", ["a", "b"]),
        ]
        for (format, arguments) in cases {
            #expect(LocalizedTextResolver.simpleFormat(format, arguments: arguments) == String(format: format, locale: Locale.current, arguments: arguments))
        }
        #expect(LocalizedTextResolver.simpleFormat("%.2f", arguments: [1.5]) == nil)
        #expect(LocalizedTextResolver.simpleFormat("%1$@", arguments: ["x"]) == nil)
        #expect(LocalizedTextResolver.simpleFormat("%d", arguments: [Int64(3)]) == nil)
    }

    @Test func mismatchedFormatsAreFilledInAsText() {
        // Matching: Foundation formats it.
        #expect(LocalizedTextResolver.checkedFormat("%.0f%%", arguments: [42.0]) == "42%")
        #expect(LocalizedTextResolver.checkedFormat("%2$@ %1$d", arguments: [Int64(3), "x"]) == "x 3")
        // A number where an object goes (Foundation off Apple platforms crashes on it), a missing argument, `%s`.
        #expect(LocalizedTextResolver.checkedFormat("%@ commits", arguments: [Int64(3)]) == "3 commits")
        #expect(LocalizedTextResolver.checkedFormat("%lld of %lld (%.0f%%)", arguments: [Int64(1), Int64(2)]) == "1 of 2 (%)")
        #expect(LocalizedTextResolver.checkedFormat("%2$@ then %1$@", arguments: [Int64(1), "b"]) == "b then 1")
        #expect(LocalizedTextResolver.checkedFormat("%s", arguments: ["x"]) == "x")
    }
}
