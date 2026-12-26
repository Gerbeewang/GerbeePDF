// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation

/// GerbeePDF 版本与仓库信息（唯一事实来源，打包脚本会读取校验）。
public enum GerbeePDFInfo {
    public static let version = "0.3.6"
    public static let build = 10
    public static let appName = "GerbeePDF"
    public static let bundleIdentifier = "com.gerbee.GerbeePDF"
    public static let finderExtensionBundleIdentifier = "com.gerbee.GerbeePDF.FinderSync"
    public static let appGroupIdentifier = "group.com.gerbee.GerbeePDF"
    public static let githubOwner = "Gerbeewang"
    public static let githubRepo = "GerbeePDF"
    public static let githubURL = URL(string: "https://github.com/Gerbeewang/GerbeePDF")!
    public static let releasesURL = URL(string: "https://github.com/Gerbeewang/GerbeePDF/releases")!
    public static let releasesAPIURL = URL(string: "https://api.github.com/repos/Gerbeewang/GerbeePDF/releases/latest")!
    public static let donateAssetPath = "assets/donate-qr-placeholder"
}
