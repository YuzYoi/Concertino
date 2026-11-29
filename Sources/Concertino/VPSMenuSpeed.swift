import SwiftUI
import ConcertinoCore

struct VPSMenuSpeed: View {
    @ObservedObject var traffic: VPSLiveTraffic
    let lang: AppLanguage

    var body: some View {
        let speed = traffic.speed
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: speed?.route.kind ?? lang.text("Network"))
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            HStack {
                reading(.upload, bytes: speed?.rate.upload)
                Spacer(minLength: 5)
                reading(.download, bytes: speed?.rate.download)
            }
        }
        .padding(.horizontal, 16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func reading(_ direction: VPSTransferFlow.Direction, bytes: Double?) -> some View {
        let value = bytes.map { bytes in
            let (divisor, unit): (Double, String) = switch bytes {
            case 1e9...: (1e9, "GB/s")
            case 1e6...: (1e6, "MB/s")
            case 1e3...: (1e3, "KB/s")
            default: (1, "B/s")
            }
            let number = bytes / divisor
            let decimals = divisor > 1 && number < 10 ? 1 : 0
            return number.formatted(.number.precision(.fractionLength(0...decimals)).locale(lang.locale)) + " " + unit
        } ?? "–"
        return HStack(spacing: 3) {
            Image(systemName: direction == .upload ? "arrow.up" : "arrow.down")
                .foregroundStyle(TransferColor(direction: direction))
            Text(verbatim: value).monospacedDigit()
        }
        .font(.callout).lineLimit(1).minimumScaleFactor(0.85)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(lang.text(direction == .upload ? "Upload" : "Download"))
        .accessibilityValue(value)
    }
}
