// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation

/// GerbeePDF 版本与仓库信息（唯一事实来源，打包脚本会读取校验）。
public enum GerbeePDFInfo {
    public static let version = "1.7.5"
    public static let build = 32
    public static let appName = "GerbeePDF"
    public static let bundleIdentifier = "com.gerbee.GerbeePDF"
    public static let finderExtensionBundleIdentifier = "com.gerbee.GerbeePDF.FinderSync"
    public static let appGroupIdentifier = "group.com.gerbee.GerbeePDF"
    public static let githubOwner = "Gerbeewang"
    public static let githubRepo = "GerbeePDF"
    public static let githubURL = URL(string: "https://github.com/Gerbeewang/GerbeePDF")!
    public static let releasesURL = URL(string: "https://github.com/Gerbeewang/GerbeePDF/releases")!
    public static let releasesAPIURL = URL(string: "https://api.github.com/repos/Gerbeewang/GerbeePDF/releases/latest")!
    public static let releasesListAPIURL = URL(string: "https://api.github.com/repos/Gerbeewang/GerbeePDF/releases?per_page=30")!
    public static let mirrorBaseURL = URL(string: "http://www.gerbee.top:18888/mirror")!
    public static let mirrorPageURL = URL(string: "http://www.gerbee.top:18888/mirror/")!
    public static let mirrorReleasesAPIURL = URL(string: "http://www.gerbee.top:18888/mirror/Gerbeewang/GerbeePDF/latest.json")!
    public static let mirrorMacOSReleasesAPIURL = URL(string: "http://www.gerbee.top:18888/mirror/Gerbeewang/GerbeePDF/latest-macos.json")!
    public static let donateAssetPath = "assets/donate-qr-placeholder"
}
