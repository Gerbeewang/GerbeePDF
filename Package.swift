// swift-tools-version:5.9
// GerbeePDF workspace — 本地离线 PDF 桌面工具（macOS）
// 分层：engines/* 为纯处理库（双架构通用二进制），apps/* 为可执行入口。
import PackageDescription

let package = Package(
    name: "GerbeePDF",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "PDFCoreKit", targets: ["PDFCoreKit"]),
        .library(name: "PDFCompressKit", targets: ["PDFCompressKit"]),
        .library(name: "PDFConvertKit", targets: ["PDFConvertKit"]),
        .library(name: "PDFOCRKit", targets: ["PDFOCRKit"]),
        .library(name: "PDFExtrasKit", targets: ["PDFExtrasKit"]),
        .executable(name: "gerbeepdf", targets: ["GerbeePDFCLI"]),
        .executable(name: "GerbeePDFApp", targets: ["GerbeePDFApp"]),
        .executable(name: "GerbeePDFFinderSync", targets: ["GerbeePDFFinderSync"]),
    ],
    targets: [
        // P0 核心：模型、文档操作、页面组织、栅格化、合并/拆分、导出图片
        .target(
            name: "PDFCoreKit",
            path: "engines/pdf-core/Sources/PDFCoreKit",
            linkerSettings: [.linkedFramework("PDFKit"), .linkedFramework("AppKit"), .linkedFramework("CoreGraphics")]
        ),
        // P0 压缩调大小
        .target(
            name: "PDFCompressKit",
            dependencies: ["PDFCoreKit"],
            path: "engines/compress/Sources/PDFCompressKit"
        ),
        // P1 批注/水印/页眉页脚/书签/加密解密/元数据/涂黑/表单签章/体积分析
        .target(
            name: "PDFConvertKit",
            dependencies: ["PDFCoreKit"],
            path: "engines/convert/Sources/PDFConvertKit"
        ),
        // P2 离线 OCR（Vision）与 Word 导出策略
        .target(
            name: "PDFOCRKit",
            dependencies: ["PDFCoreKit", "PDFConvertKit"],
            path: "engines/ocr/Sources/PDFOCRKit",
            linkerSettings: [.linkedFramework("Vision"), .linkedFramework("CoreImage")]
        ),
        // 扩展能力：提取内嵌图/裁剪/改纸张/N合1/小册子/海报/修复/拍平/色彩/元数据/对比/导入/工作流
        .target(
            name: "PDFExtrasKit",
            dependencies: ["PDFCoreKit", "PDFCompressKit", "PDFConvertKit", "PDFOCRKit"],
            path: "engines/extras/Sources/PDFExtrasKit",
            linkerSettings: [.linkedFramework("CoreImage"), .linkedFramework("CoreText"), .linkedFramework("WebKit")]
        ),
        // 命令行伴侣
        .executableTarget(
            name: "GerbeePDFCLI",
            dependencies: ["PDFCoreKit", "PDFCompressKit", "PDFConvertKit", "PDFOCRKit", "PDFExtrasKit"],
            path: "apps/cli/Sources/GerbeePDFCLI"
        ),
        // 主 App（SwiftUI，无 sandbox，文件路径 + 书签流转）
        // Finder Sync 扩展（-e _NSExtensionMain，沙盒签名由打包脚本完成）
        .executableTarget(
            name: "GerbeePDFFinderSync",
            dependencies: ["PDFCoreKit"],
            path: "apps/macos-app/Sources/GerbeePDFFinderSync",
            linkerSettings: [
                .linkedFramework("FinderSync"),
                .linkedFramework("AppKit"),
                .linkedFramework("UserNotifications"),
                .unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain"]),
            ]
        ),
        .executableTarget(
            name: "GerbeePDFApp",
            dependencies: ["PDFCoreKit", "PDFCompressKit", "PDFConvertKit", "PDFOCRKit", "PDFExtrasKit"],
            path: "apps/macos-app/Sources/GerbeePDFApp",
            linkerSettings: [.linkedFramework("SwiftUI"), .linkedFramework("AppKit"), .linkedFramework("UserNotifications")]
        ),
        .testTarget(
            name: "GerbeePDFTests",
            dependencies: ["PDFCoreKit", "PDFCompressKit", "PDFConvertKit", "PDFOCRKit", "PDFExtrasKit", "GerbeePDFApp"],
            path: "tests/GerbeePDFTests"
        ),
    ]
)
