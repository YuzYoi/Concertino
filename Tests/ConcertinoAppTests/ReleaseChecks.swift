import Foundation
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

func checkUpdates() throws {
    func check(_ tag: String = "0.1.0", name: String = "Concertino 0.1.0 (Build 10)",
               status: Int = 200, draft: Bool = false, preview: Bool = false) -> ReleaseCheck {
        let data = try! JSONSerialization.data(withJSONObject: [
            "name": name, "tag_name": tag, "draft": draft, "prerelease": preview,
            "html_url": "https://example.invalid/"
        ])
        return ReleaseCheck.result(status: status, data: data, version: "0.1.0", build: 9)
    }
    try expect(check() == .available(version: "0.1.0", build: 10)
               && check(name: "Concertino 0.1.0 (Build 9)") == .current
               && check(name: "Concertino 0.1.0 (Build 8)") == .current,
               "A new build of the same version should also be discoverable")
    try expect(check("v0.10.0", name: "Concertino 0.10.0") == .available(version: "0.10.0", build: nil)
               && check("0.0.100") == .current && check(name: "Concertino 0.1.0") == .unknownBuild,
               "Compare version numbers as integers before comparing build numbers")
    try expect(check(status: 404) == .noPublicRelease && check(status: 429) == .rateLimited
               && check(status: 403) == .failed && check(status: 500) == .failed
               && check(preview: true) == .failed && check(draft: true) == .failed
               && ReleaseCheck.result(status: 200, data: Data(), version: "0.1.0", build: 9) == .failed,
               "Private, malformed, unavailable and prerelease responses must not claim the app is up to date")
    for tag in ["", "v1.0", "1.0.0-beta", "0.2..1", "0.-2.0", "https://example.invalid/1.0.0", "01.0.0"] {
        try expect(check(tag) == .failed, "Unexpected release tag format accepted")
    }
    try expect(ReleaseCheck.page.absoluteString == "https://github.com/idealstarry/Concertino/releases/latest",
               "The upgrade destination must stay on the official releases page")
}
