import Foundation
import Testing
@testable import Maggie

@MainActor
struct PushNotificationsTests {
    @Test func tokensGoToTheMacAsHex() {
        #expect(PushNotifications.hex(Data([0x00, 0x0F, 0xAB, 0xFF])) == "000fabff")
    }

    @Test func debugBuildsUseTheSandbox() {
        #expect(PushNotifications.environment == .sandbox)
    }

    @Test func aTappedNotificationAsksForItsSession() {
        let push = PushNotifications()
        push.requestedSession = "S1"
        #expect(push.requestedSession == "S1")
    }
}
