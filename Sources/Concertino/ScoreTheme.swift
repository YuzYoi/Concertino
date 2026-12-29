import SwiftUI

extension ScoreTheme {
    func title(_ language: AppLanguage) -> String {
        switch self {
        case .music: language.text("Music")
        case .mystery: language.text("Detective Conan")
        }
    }
}

struct ScoreThemePicker: View {
    @AppStorage(ScoreTheme.preferenceKey) private var selected = ScoreTheme.music
    let language: AppLanguage
    @Binding var colored: Bool

    var body: some View {
        HStack {
            Text(verbatim: language.text("Group theme"))
            Spacer()
            SettingsModePicker(selection: $selected, modes: ScoreTheme.allCases, label: language.text("Group theme"),
                               symbol: SettingsPickerIcon.theme, title: { $0.title(language) })
        }
        HStack {
            Text(verbatim: language.text("Group avatars"))
            Spacer()
            SettingsModePicker(
                selection: $colored, modes: [false, true],
                label: language.text("Group avatars"), symbol: { .system($0 ? "paintpalette" : "pencil.tip") },
                title: { $0 ? language.text("Multicolor") : language.text("Line art") }
            )
        }
    }
}
