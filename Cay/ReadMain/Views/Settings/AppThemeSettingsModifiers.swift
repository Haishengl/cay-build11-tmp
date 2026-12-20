import SwiftUI

private struct AppThemeSettingsLifecycleModifier: ViewModifier {
    let themeManager: AppThemeManager
    let editingDarkMode: Bool
    let syncEditingModeWithActiveTheme: () -> Void
    let syncEditingTheme: () -> Void

    func body(content: Content) -> some View {
        content
            .onAppear {
                syncEditingModeWithActiveTheme()
                syncEditingTheme()
            }
            .onChange(of: themeManager.currentThemeId) {
                if !editingDarkMode { syncEditingTheme() }
            }
            .onChange(of: themeManager.darkThemeId) {
                if editingDarkMode { syncEditingTheme() }
            }
            .onChange(of: editingDarkMode) {
                syncEditingTheme()
            }
            .onChange(of: themeManager.activeThemeModeIsDark) {
                if themeManager.followSystemTheme {
                    syncEditingModeWithActiveTheme()
                    syncEditingTheme()
                }
            }
    }
}

private struct AppThemeSettingsPresentationsModifier: ViewModifier {
    @Binding var showingSaveDialog: Bool
    @Binding var newThemeName: String
    @Binding var showingDeleteConfirm: Bool
    @Binding var themeToDelete: AppTheme?
    @Binding var showingRenameDialog: Bool
    @Binding var themeToRename: AppTheme?
    @Binding var renameText: String
    @Binding var importErrorMessage: String?
    @Binding var showingImportError: Bool
    let saveNewTheme: () -> Void
    let confirmDeleteTheme: () -> Void
    let renameTheme: () -> Void

    func body(content: Content) -> some View {
        content
            .alert("保存主题", isPresented: $showingSaveDialog) {
                TextField("主题名称", text: $newThemeName)
                Button("保存", action: saveNewTheme)
                Button("取消", role: .cancel) { }
            }
            .alert("删除主题", isPresented: $showingDeleteConfirm) {
                Button("删除", role: .destructive, action: confirmDeleteTheme)
                Button("取消", role: .cancel) { themeToDelete = nil }
            } message: {
                Text("确定要删除「\(themeToDelete?.name ?? "")」吗？")
            }
            .alert("重命名主题", isPresented: $showingRenameDialog) {
                TextField("新名称", text: $renameText)
                Button("确定", action: renameTheme)
                Button("取消", role: .cancel) { themeToRename = nil }
            }
            .alert("操作失败", isPresented: $showingImportError) {
                Button("确定", role: .cancel) { }
            } message: {
                Text(importErrorMessage ?? "未知错误")
            }
    }
}

extension View {
    func appThemeSettingsLifecycle(
        themeManager: AppThemeManager,
        editingDarkMode: Bool,
        syncEditingModeWithActiveTheme: @escaping () -> Void,
        syncEditingTheme: @escaping () -> Void
    ) -> some View {
        modifier(AppThemeSettingsLifecycleModifier(
            themeManager: themeManager,
            editingDarkMode: editingDarkMode,
            syncEditingModeWithActiveTheme: syncEditingModeWithActiveTheme,
            syncEditingTheme: syncEditingTheme
        ))
    }

    func appThemeSettingsPresentations(
        showingSaveDialog: Binding<Bool>,
        newThemeName: Binding<String>,
        showingDeleteConfirm: Binding<Bool>,
        themeToDelete: Binding<AppTheme?>,
        showingRenameDialog: Binding<Bool>,
        themeToRename: Binding<AppTheme?>,
        renameText: Binding<String>,
        importErrorMessage: Binding<String?>,
        showingImportError: Binding<Bool>,
        saveNewTheme: @escaping () -> Void,
        confirmDeleteTheme: @escaping () -> Void,
        renameTheme: @escaping () -> Void
    ) -> some View {
        modifier(AppThemeSettingsPresentationsModifier(
            showingSaveDialog: showingSaveDialog,
            newThemeName: newThemeName,
            showingDeleteConfirm: showingDeleteConfirm,
            themeToDelete: themeToDelete,
            showingRenameDialog: showingRenameDialog,
            themeToRename: themeToRename,
            renameText: renameText,
            importErrorMessage: importErrorMessage,
            showingImportError: showingImportError,
            saveNewTheme: saveNewTheme,
            confirmDeleteTheme: confirmDeleteTheme,
            renameTheme: renameTheme
        ))
    }
}
