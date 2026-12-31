import ConcertinoCore
import ImageIO
import SwiftUI

/// Keep image decoding off the main thread and limit concurrent work when
/// scrolling through a conversation with many screenshots.
actor TranscriptPictures {
    static let shared = TranscriptPictures()

    func load(_ attachment: MessageAttachment, preview: Bool) -> CGImage? {
        guard !Task.isCancelled, let bytes = attachment.imageData(), !Task.isCancelled else { return nil }
        return decode(bytes, maxPixels: preview ? 3072 : 600)
    }

    func load(_ screenshot: VisualizationFile.Screenshot) -> CGImage? {
        guard !Task.isCancelled, let bytes = screenshot.data(), !Task.isCancelled else { return nil }
        return decode(bytes, maxPixels: 1600)
    }

    private func decode(_ bytes: Data, maxPixels: Int) -> CGImage? {
        return autoreleasepool {
            guard let source = CGImageSourceCreateWithData(bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let type = CGImageSourceGetType(source) as String?,
                  ["public.png", "public.jpeg", "public.heic", "public.heif", "public.avif",
                   "org.webmproject.webp", "com.compuserve.gif"].contains(type),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let w = properties[kCGImagePropertyPixelWidth] as? Int, (1...32_768).contains(w),
                  let h = properties[kCGImagePropertyPixelHeight] as? Int, (1...32_768).contains(h),
                  w * h <= 100_000_000, !Task.isCancelled else { return nil }
            return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixels
            ] as CFDictionary)
        }
    }
}

struct MessageAttachments: View {
    let files: [MessageAttachment]
    let terms: [String]

    var body: some View {
        let pictures = files.filter(\.isImage)
        VStack(alignment: .leading, spacing: 6) {
            if pictures.count == 1 {
                thumbnail(pictures, at: 0)
            } else if !pictures.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 98), spacing: 6)], spacing: 6) {
                    ForEach(pictures.indices, id: \.self) { index in
                        thumbnail(pictures, at: index)
                    }
                }
                .frame(maxWidth: pictures.count == 2 ? 294 : 444)
            }
            ForEach(files.indices, id: \.self) { i in
                if !files[i].isImage, let name = files[i].name {
                    Label { Text(MessageHighlight.string(name, terms: terms)) } icon: { Image(systemName: "doc") }
                        .font(.callout).lineLimit(2).truncationMode(.middle)
                }
            }
        }
    }

    private func thumbnail(_ pictures: [MessageAttachment], at index: Int) -> some View {
        AttachmentThumbnail(pictures: pictures, index: index, terms: terms).id(pictures[index])
    }
}

private struct AttachmentThumbnail: View {
    @Environment(\.appLanguage) private var lang
    let pictures: [MessageAttachment]
    let index: Int
    let terms: [String]
    @ViewState private var image: CGImage?
    @ViewState private var failed = false
    @ViewState private var previewing = false

    var body: some View {
        let file = pictures[index]
        let title = file.name ?? lang.text("Image %@", lang.number(index + 1))
        let single = pictures.count == 1
        VStack(alignment: .leading, spacing: 4) {
            // Keep exactly the same layout while loading and on failure.
            // Unsupported dimensions use a fixed slot with an aspect-fit image.
            let size = file.imageSize
            let aspect = size.map { CGFloat($0.width) / CGFloat($0.height) } ?? 1.9
            let width = min(300, CGFloat(size?.width ?? 540) / 2, 168 * aspect)
            Group {
                if single {
                    Color.clear.aspectRatio(aspect, contentMode: .fit).frame(maxWidth: width)
                } else {
                    Color.clear.frame(height: 96)
                }
            }
            .overlay {
                if let image {
                    Button { previewing = true } label: {
                        let picture = Image(decorative: image, scale: 2).resizable()
                        if single {
                            picture.scaledToFit().clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        } else {
                            Color.clear.overlay { picture.scaledToFill() }
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }
                    .buttonStyle(.plain).help(lang.text("View image"))
                    .accessibilityLabel(lang.text("View image") + " " + title)
                    .sheet(isPresented: $previewing) {
                        AttachmentPreview(pictures: pictures, initial: index)
                    }
                } else {
                    RoundedRectangle(cornerRadius: 8).fill(.quaternary)
                        .overlay {
                            if failed {
                                Label(lang.text("Image unavailable"), systemImage: "photo")
                                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                            } else {
                                Image(systemName: "photo").foregroundStyle(.secondary).accessibilityLabel(title)
                            }
                        }
                }
            }
            if let name = file.name {
                Text(MessageHighlight.string(name, terms: terms)).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
        }
        .task(id: file) {
            guard image == nil else { return }
            let result = await TranscriptPictures.shared.load(file, preview: false)
            guard !Task.isCancelled else { return }
            image = result
            failed = result == nil
        }
    }
}

private struct AttachmentPreview: View {
    @Environment(\.appLanguage) private var lang
    @Environment(\.dismiss) private var dismiss
    // Keep the gallery and its selection together if the transcript updates.
    @ViewState private var pictures: [MessageAttachment]
    @ViewState private var index: Int
    @ViewState private var image: CGImage?
    @ViewState private var failed = false
    @ViewState private var zoomed = false

    init(pictures: [MessageAttachment], initial: Int) {
        _pictures = ViewState(initialValue: pictures)
        _index = ViewState(initialValue: initial)
    }

    var body: some View {
        let file = pictures[index]
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                Text(verbatim: file.name ?? lang.text("Image %@", lang.number(index + 1)))
                    .font(.headline.weight(.regular)).lineLimit(1).truncationMode(.middle)
                Spacer()
                if pictures.count > 1 {
                    Button { if index > 0 { index -= 1 } } label: { Image(systemName: "chevron.left") }
                        .keyboardShortcut(.leftArrow, modifiers: []).disabled(index == 0)
                        .accessibilityLabel(lang.text("Previous image"))
                    Text(verbatim: "\(index + 1) / \(pictures.count)").monospacedDigit().foregroundStyle(.secondary)
                    Button { if index + 1 < pictures.count { index += 1 } } label: { Image(systemName: "chevron.right") }
                        .keyboardShortcut(.rightArrow, modifiers: []).disabled(index + 1 == pictures.count)
                        .accessibilityLabel(lang.text("Next image"))
                }
                Button { zoomed.toggle() } label: {
                    Image(systemName: zoomed ? "minus.magnifyingglass" : "plus.magnifyingglass")
                }
                .disabled(image == nil)
                .accessibilityLabel(lang.text(zoomed ? "Fit to window" : "Zoom in"))
                Button { dismiss() } label: { Image(systemName: "xmark") }
                    .keyboardShortcut(.cancelAction).accessibilityLabel(lang.text("Close"))
            }
            .buttonStyle(.plain)
            Group {
                if let image {
                    let picture = Image(decorative: image, scale: 1)
                    if zoomed {
                        ScrollView([.horizontal, .vertical]) { picture.compactScrollContent() }
                    } else {
                        picture.resizable().scaledToFit().frame(maxWidth: CGFloat(image.width), maxHeight: CGFloat(image.height))
                    }
                } else if failed {
                    Text(lang.text("Image unavailable")).foregroundStyle(.secondary)
                } else { ProgressView().controlSize(.small) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(18).frame(width: 670, height: 492)
        .task(id: file) {
            image = nil
            failed = false
            zoomed = false
            let result = await TranscriptPictures.shared.load(file, preview: true)
            guard !Task.isCancelled else { return }
            image = result
            failed = result == nil
        }
    }
}
