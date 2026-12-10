import Foundation
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

enum VPSTrafficChecks {
    @MainActor static func missedSamples() throws {
        let live = VPSLiveTraffic()
        let host = "192.0.2.12", app = "/Applications/ChatGPT.app"
        let addresses = ["fixture": Set([host])]
        func observe(_ time: Double, _ bytes: Int) throws {
            let row: [String: Any] = ["id": "1", "chains": ["route"], "upload": bytes, "download": 0,
                                      "metadata": ["processPath": app + "/Contents/MacOS/ChatGPT"]]
            let data = try JSONSerialization.data(withJSONObject: ["connections": [row]])
            let table = ",state,bytes_in,bytes_out,\ntcp4 192.0.2.1:50000<->\(host):9443,Established,0,\(bytes),\n"
            guard let apps = VPSApplicationSnapshot(data: data, sockets: nil, time: time),
                  let sockets = VPSSocketSnapshot(table: table, addresses: [host], sampledAt: time) else {
                throw AppCheckFailure("Invalid traffic fixture")
            }
            live.observeApplications(apps)
            live.observeSockets(sockets, addresses: addresses)
        }
        func check(_ direction: VPSActivity) throws {
            try expect(live.applications?["route"]?[app]?.activity == direction, "Unexpected application activity")
            try expect(live.connections["fixture"]?[9443] == direction, "Unexpected protocol activity")
        }
        func miss() {
            live.observeApplications(nil)
            live.observeSockets(nil, addresses: addresses)
        }
        try observe(10, 30)
        try observe(12, 50)
        try check(.sending)
        miss()
        try check(.connected)
        try observe(16, 500)
        try check(.connected)
        try observe(18, 504)
        try check(.sending)
        try expect(live.applications?["route"]?[app]?.upload == 2, "The recovered rate must use only the latest delta")
        miss()
        miss()
        try expect(live.applications == nil && live.connections.isEmpty, "Repeated misses should clear unavailable branches")
    }
}
