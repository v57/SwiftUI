import XCTest

/// Runs a file of steps (`STEPS`) against an app and writes its pictures to a folder (`OUT`), so that the same steps can
/// be compared on Apple's SwiftUI and on ours. One step a line, `#` for comments; a step that fails is reported and the
/// rest go on. `Logins` also names `Logins, 10`.
///
///     launch dev.v57.git --args     activate        terminate
///     tap Settings                  tap 2 Delete    (the second one)       tapat 200 300     long Row
///     type some text                clear           return                 back
///     swipe up|down|left|right      drag 200 600 200 300                   wait 1.5
///     shot name                     tree name       has Label              alert Allow
///     dark | light                  rotate left|right|portrait
final class Steps: XCTestCase {
    @MainActor func testSteps() throws {
        let environment = ProcessInfo.processInfo.environment
        let steps = try String(contentsOfFile: XCTUnwrap(environment["STEPS"]), encoding: .utf8)
        let out = try XCTUnwrap(environment["OUT"])
        continueAfterFailure = true
        var app = XCUIApplication(bundleIdentifier: "dev.v57.swiftui.driver")
        for line in steps.split(separator: "\n").map({ $0.trimmingCharacters(in: .whitespaces) }) where !line.isEmpty && !line.hasPrefix("#") {
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            let verb = parts[0], rest = parts.count > 1 ? parts[1] : ""
            let words = rest.split(separator: " ").map(String.init), numbers = words.compactMap(Double.init)
            func point(_ x: Double, _ y: Double) -> XCUICoordinate {
                app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y))
            }
            func type(_ text: String) {
                if app.keyboards.firstMatch.exists { app.typeText(text) } else { fail("no keyboard is up") }
            }
            func fail(_ why: String) { print("STEP FAILED: \(line): \(why)") }
            func element() -> XCUIElement? {
                var label = rest, index = 0
                if words.count > 1, let number = Int(words[0]) { (label, index) = (words.dropFirst().joined(separator: " "), number - 1) }
                let named = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@ OR identifier == %@ OR placeholderValue == %@ OR label BEGINSWITH %@", label, label, label, label + ", "))
                guard named.firstMatch.waitForExistence(timeout: 4) else { return nil }
                // The one that takes the tap: a button before the text in it
                let all = named.allElementsBoundByIndex.filter { $0.frame.width > 0 && app.frame.intersects($0.frame) }
                let controls = all.filter { [.button, .cell, .switch, .link, .textField, .secureTextField, .searchField, .tab].contains($0.elementType) }
                let pick = controls.isEmpty ? all : controls
                return index < pick.count ? pick[index] : nil
            }
            func press(_ body: (XCUICoordinate) -> Void) {
                guard let found = element() else { return fail("nothing named so") }
                body(found.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
            }
            switch verb {
            case "launch":
                app = XCUIApplication(bundleIdentifier: words[0])
                app.launchArguments = Array(words.dropFirst())
                app.launch()
            case "activate": app.activate()
            case "terminate": app.terminate()
            case "tap": press { $0.tap() }
            case "double": press { $0.doubleTap() }
            case "long": press { $0.press(forDuration: 0.8) }
            case "tapat": point(numbers[0], numbers[1]).tap()
            case "longat": point(numbers[0], numbers[1]).press(forDuration: 0.8)
            case "drag": point(numbers[0], numbers[1]).press(forDuration: numbers.count > 4 ? numbers[4] : 0.05, thenDragTo: point(numbers[2], numbers[3]))
            case "type": type(rest)
            case "return": type("\n")
            case "clear": type(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 60))
            case "back": point(2, 400).press(forDuration: 0.05, thenDragTo: point(300, 400))
            case "swipe": switch rest { case "up": app.swipeUp(); case "down": app.swipeDown(); case "left": app.swipeLeft(); default: app.swipeRight() }
            case "wait": Thread.sleep(forTimeInterval: numbers.first ?? 1)
            case "shot":
                try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(out)/\(rest).png"))
            case "tree": try? app.debugDescription.write(toFile: "\(out)/\(rest).txt", atomically: true, encoding: .utf8)
            case "has": if element() == nil { fail("not there") }
            case "alert":
                let button = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons[rest]
                if button.waitForExistence(timeout: 3) { button.tap() }
            case "dark": XCUIDevice.shared.appearance = .dark
            case "light": XCUIDevice.shared.appearance = .light
            case "rotate": XCUIDevice.shared.orientation = rest == "left" ? .landscapeLeft : rest == "right" ? .landscapeRight : .portrait
            default: fail("no such step")
            }
            if app.state == .notRunning, !["terminate", "dark", "light", "rotate"].contains(verb) { fail("the app is gone") }
        }
    }
}
