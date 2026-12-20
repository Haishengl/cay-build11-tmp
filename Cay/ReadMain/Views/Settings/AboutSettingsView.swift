import SwiftUI

struct AboutSettingsView: View {
    var body: some View {
        List {
            settingsCardRow(topGap: SettingsCardMetrics.groupTopGap) {
                HStack(spacing: 12) {
                    AppThemeSettingsLabel("版本号", systemImage: "number.circle")

                    Spacer(minLength: 8)

                    Text(AppInfo.displayVersion)
                        .appThemeText(.secondary)
                        .textSelection(.enabled)
                }
            }
        }
        .settingsCardListStyle()
        .navigationTitle("关于")
        .navigationBarTitleDisplayMode(.inline)
    }
}

#Preview {
    NavigationStack {
        AboutSettingsView()
    }
}
