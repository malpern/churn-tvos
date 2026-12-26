import ObjectiveC
import XCTest

/// Before every tap, XCTest waits a minute or more for the app's animations to
/// end. On a busy Mac the simulator can lose track of one while a movie plays:
/// nothing is moving, but each tap waits its minute, the player's controls are
/// gone by then, and one test took eleven minutes to fail (seen live
/// 2026-12-26, with the app idle and no animation in it).
///
/// The iPad's keyboard does the same when the field it belongs to goes away, as
/// a key's does once it is accepted: that test waited four minutes in four runs
/// of nine, and failed once tests had three.
///
/// So while a test has a movie, or asks, XCTest waits for the app to be idle but
/// not for its animations. XCTest has no setting for that. If a new Xcode renames
/// the method, nothing changes and tests wait as they did before.
@MainActor
enum TapsWhilePlaying {
    /// The movie of the test that is running. Tests in one runner take turns.
    fileprivate(set) static weak var movie: TestMovie?
    private static var typing = false

    static func dontWaitForAnimations(during movie: TestMovie) {
        self.movie = movie
        _ = replaced
    }

    /// Until the end of the test.
    static func dontWaitForTheKeyboard(in test: XCTestCase) {
        typing = true
        test.addTeardownBlock { @MainActor in typing = false }
        _ = replaced
    }

    private typealias Wait = @convention(c) (AnyObject, Selector, ObjCBool, ObjCBool, ObjCBool) -> Void

    private static let replaced: Bool = {
        let name = NSSelectorFromString("waitForQuiescenceIncludingAnimationsIdle:usingActivity:isPreEvent:")
        guard let process = NSClassFromString("XCUIApplicationProcess"),
              let method = class_getInstanceMethod(process, name),
              let types = method_getTypeEncoding(method), String(cString: types) == "v28@0:8B16B20B24" else { return false }
        let wait = unsafeBitCast(method_getImplementation(method), to: Wait.self)
        let block: @convention(block) (AnyObject, ObjCBool, ObjCBool, ObjCBool) -> Void = { process, animations, activity, before in
            let playing = MainActor.assumeIsolated { TapsWhilePlaying.movie != nil || TapsWhilePlaying.typing }
            wait(process, name, ObjCBool(animations.boolValue && !playing), activity, before)
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
        return true
    }()
}
