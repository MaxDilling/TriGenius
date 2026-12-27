import Testing
@testable import TriGenius

struct FormZoneTests {
    @Test(arguments: [(-30.0, FormZone.overreaching), (-29.9, .building), (-10, .grey), (4.9, .grey), (5, .fresh), (19.9, .fresh), (20, .veryFresh)])
    func bounds(tsb: Double, zone: FormZone) {
        #expect(FormZone(tsb: tsb) == zone)
    }
}
