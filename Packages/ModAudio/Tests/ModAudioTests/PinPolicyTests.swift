import Testing
@testable import ModAudio

struct PinPolicyTests {
    @Test func firstRunKeepsTheDeviceInUseFirst() {
        #expect(PinPolicy.merged(priority: [], connected: ["builtin", "usb"], current: "usb") == ["usb", "builtin"])
    }

    @Test func newDevicesGoLast() {
        #expect(PinPolicy.merged(priority: ["builtin"], connected: ["airpods", "builtin"], current: "airpods") == ["builtin", "airpods"])
    }

    @Test func targetIsHighestConnected() {
        let priority = ["usb", "builtin", "airpods"]
        #expect(PinPolicy.target(priority: priority, connected: ["airpods", "builtin"]) == "builtin")
        #expect(PinPolicy.target(priority: priority, connected: ["other"]) == nil)
    }

    @Test func promotionMovesToTop() {
        #expect(PinPolicy.promoted("airpods", in: ["builtin", "airpods", "usb"]) == ["airpods", "builtin", "usb"])
        #expect(PinPolicy.promoted("new", in: ["builtin"]) == ["new", "builtin"])
    }
}
