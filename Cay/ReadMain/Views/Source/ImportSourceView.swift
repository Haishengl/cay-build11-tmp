import SwiftUI
import UniformTypeIdentifiers

// MARK: - 导入视图
struct ImportSourceView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(SourceService.self) private var sourceService
    
    let onSuccess: () -> Void
    
    @State private var sourceText = ""
    @State private var isImporting = false
    @State private var resultMessage: String?
    @State private var isSuccess = false
    @State private var showFileImporter = false
    
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // 提示信息
                HStack {
                    Image(systemName: "info.circle")
                    Text("支持 Cay 书源（.cay）与 JSON 配置数据")
                    Spacer()
                    Button {
                        showFileImporter = true
                    } label: {
                        Label("从文件导入", systemImage: "folder")
                            .labelStyle(.titleAndIcon)
                    }
                    .buttonStyle(.borderless)
                }
                .font(.themed(.caption))
                .appThemeText(.secondary)
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.systemGroupedBackground))
                
                // 输入框
                TextEditor(text: $sourceText)
                    .font(.system(.body, design: .monospaced))
                    .padding(8)
                
                // 结果提示
                if let msg = resultMessage {
                    HStack {
                        Image(systemName: isSuccess ? "checkmark.circle.fill" : "xmark.circle.fill")
                        Text(msg)
                    }
                    .foregroundColor(isSuccess ? .green : .red)
                    .padding()
                }
                
                // 导入按钮
                Button {
                    performImport()
                } label: {
                    if isImporting {
                        ProgressView()
                    } else {
                        Text("导入")
                            .fontWeight(.semibold)
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(sourceText.isEmpty || isImporting)
                .padding()
            }
            .navigationTitle("导入配置文件")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 12) {
                        Button {
                            showFileImporter = true
                        } label: {
                            Label("文件", systemImage: "folder")
                        }

                        Button {
                            if let text = UIPasteboard.general.string {
                                sourceText = text
                            }
                        } label: {
                            Label("粘贴", systemImage: "doc.on.clipboard")
                        }
                    }
                }
            }
            .copiedFileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: CayImportFormat.sourceTypes,
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    importFromFile(url)
                case .failure(let error):
                    Logger.warning("[配置导入] 文件选择失败: \(error)")
                    resultMessage = "文件导入失败：\(error.localizedDescription)"
                    isSuccess = false
                }
            }
        }
    }
    
    private func performImport() {
        isImporting = true
        Task {
            if let result = await SmartImportService.smartImport(from: sourceText) {
                resultMessage = result.message
                isSuccess = result.isSuccess
                if result.isSuccess {
                    onSuccess()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                        dismiss()
                    }
                }
            } else {
                resultMessage = "无法识别的数据格式（支持配置文件/朗读源/替换规则）"
                isSuccess = false
            }
            isImporting = false
        }
    }

    private func importFromFile(_ url: URL) {
        var raw = Data()
        do {
            raw = try Data(contentsOf: url)
            guard url.pathExtension.lowercased() == "cay" else {
                resultMessage = "「\(url.lastPathComponent)」不是 .cay 文件。配置导入只接受 Cay 书源（.cay）。"
                isSuccess = false
                return
            }
            let data = try CaySourceCipher.unseal(raw)
            guard let content = String(data: data, encoding: .utf8) else {
                resultMessage = "无法读取「\(url.lastPathComponent)」：解密后的内容不是 UTF-8 文本。"
                isSuccess = false
                return
            }
            sourceText = content
            resultMessage = "已读取「\(url.lastPathComponent)」，点击“导入”完成"
            isSuccess = true
        } catch let error as CaySourceCipherError {
            Logger.warning("[配置导入] 解密失败: \(error)")
            let sniffed = ImportDiagnostics.sniff(raw)
            resultMessage = "「\(url.lastPathComponent)」不是 Cay 导出的加密书源（识别为：\(sniffed)）。\(error.localizedDescription)"
            isSuccess = false
        } catch {
            Logger.warning("[配置导入] 读取文件失败: \(error)")
            resultMessage = "读取文件失败：\(error.localizedDescription)"
            isSuccess = false
        }
    }
}
