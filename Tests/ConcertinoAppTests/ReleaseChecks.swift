import Foundation
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

func checkUpdates() throws {
    func check(_ tag: String = "0.1.0", name: String = "v0.1.0",
               status: Int = 200, draft: Bool = false, preview: Bool = false) -> ReleaseCheck {
        let data = try! JSONSerialization.data(withJSONObject: [
            "name": name, "tag_name": tag, "draft": draft, "prerelease": preview,
            "html_url": "https://example.invalid/"
        ])
        return ReleaseCheck.result(status: status, data: data, version: "0.1.0")
    }
    try expect(check() == .current && check("v0.1.0", name: "") == .current
               && check(name: "Concertino 0.1.0 (Build 99)") == .current,
               "Titles and local build numbers must not trigger an update for the same tag")
    try expect(check("v0.10.0", name: "v0.10.0") == .available(version: "0.10.0")
               && check("0.1.1") == .available(version: "0.1.1") && check("0.0.100") == .current,
               "Compare numeric versions with or without the v prefix")
    try expect(check(status: 404) == .noPublicRelease && check(status: 429) == .rateLimited
               && check(status: 403) == .failed && check(status: 500) == .failed
               && check(preview: true) == .failed && check(draft: true) == .failed
               && ReleaseCheck.result(status: 200, data: Data(), version: "0.1.0") == .failed,
               "Private, malformed, unavailable and prerelease responses must not claim the app is up to date")
    for tag in ["", "v1.0", "1.0.0-beta", "0.2..1", "0.-2.0", "https://example.invalid/1.0.0", "01.0.0"] {
        try expect(check(tag) == .failed, "Unexpected release tag format accepted")
    }
    try expect(ReleaseCheck.page.absoluteString == "https://github.com/idealstarry/Concertino/releases/latest",
               "The upgrade destination must stay on the official releases page")
}
