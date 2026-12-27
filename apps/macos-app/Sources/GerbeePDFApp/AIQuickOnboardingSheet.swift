// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import SwiftUI
import PDFConvertKit
import AppKit

/// AI 助手首次使用引导弹窗（可选安装本地模型、或切换到在线 API / 稍后再说；不强制安装）。
struct AIOnboardingSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onDownloadLocal: () -> Void
    let onConfigureAPI: () -> Void
    let onQuickExtract: () -> Void
    let onClose: () -> Void

    @ObservedObject private var registry = LLMModelRegistry.shared
    @ObservedObject private var downloads = LLMDownloadManager.shared

    private var recommended: LLMCatalogModel? {
        LLMCatalog.models.first(where: \.recommended) ?? LLMCatalog.models.first
    }

    private var activeTask: LLMDownloadTask? {
        guard let id = recommended?.id else { return nil }
        return downloads.task(for: id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "sparkles").font(.system(size: 26, weight: .semibold)).foregroundStyle(.purple)
                VStack(alignment: .leading, spacing: 2) {
                    Text("首次使用 AI 助手").font(.title2.bold())
                    Text("让总结和问答由大模型真正理解文档内容来生成。本地模型可选安装；不想安装也可以改用在线 API。")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            Divider()
            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("方案一：安装本地模型（推荐）", systemImage: "cpu").font(.headline)
                        Spacer()
                        Text("全程离线 · 免费 · 不上传文档").font(.caption).foregroundStyle(.green)
                    }
                    if let model = recommended {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(model.name).font(.callout.weight(.medium))
                                Text("\(ByteCountFormatter.string(fromByteCount: model.totalBytes, countStyle: .file)) · \(model.license) · \(model.summary)")
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if registry.isInstalled(model) {
                                Label("已安装", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.caption)
                            } else if let task = activeTask {
                                VStack(alignment: .trailing, spacing: 3) {
                                    ProgressView(value: task.progress).frame(width: 130)
                                    Text(task.stateText).font(.caption2).foregroundStyle(.secondary)
                                    Button("取消") { task.cancel() }.controlSize(.mini)
                                }
                            } else {
                                Button("下载此模型") { onDownloadLocal() }.buttonStyle(.borderedProminent)
                            }
                        }
                        .padding(8)
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    }
                    Text("也可在「AI 设置」中选择其他模型（更小/更大）或导入自己的 GGUF 文件。")
                        .font(.caption2).foregroundStyle(.tertiary)
                }.padding(4)
            }
            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    Label("方案二：使用在线 API", systemImage: "network").font(.headline)
                    Text("支持 OpenAI / DeepSeek / 通义千问 / 硅基流动 / 本地 Ollama 等任意 OpenAI 兼容接口；需要配置 API Key，会把文档文本发送到所选服务。")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("去配置 API…") { onConfigureAPI() }
                }.padding(4)
            }
            HStack {
                Button("暂不设置，稍后在 AI 设置中选择") { onQuickExtract() }
                Spacer()
                Button("关闭") { onClose() }
            }
        }
        .padding(22)
        .frame(width: 640)
        .onAppear { registry.scanDisk() }
    }
}
