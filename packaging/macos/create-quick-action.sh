#!/usr/bin/env bash
# GerbeePDF Quick Action（快速操作）兜底安装脚本
# 当 Finder Sync 扩展未启用/受限时的替代方案：在 Finder 选中文件后右键 → 快速操作 → GerbeePDF 合并/压缩
# 用法: bash packaging/macos/create-quick-action.sh [gerbeepdf-cli 路径]
set -euo pipefail
CLI="${1:-/Applications/GerbeePDF.app/Contents/MacOS/gerbeepdf-cli}"
SERVICES_DIR="$HOME/Library/Services"
mkdir -p "$SERVICES_DIR"

# 1) 合并为 PDF 快速操作
QA_MERGE="$SERVICES_DIR/GerbeePDF-快速合并.workflow"
rm -rf "$QA_MERGE"; mkdir -p "$QA_MERGE/Contents"
cat > "$QA_MERGE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>NSServices</key><array><dict>
<key>NSMenuItem</key><dict><key>default</key><string>GerbeePDF：快速合并为 PDF</string></dict>
<key>NSMessage</key><string>runWorkflowAsService</string>
<key>NSRequiredContext</key><dict><key>NSApplicationIdentifier</key><string>com.apple.finder</string></dict>
<key>NSBackgroundColorName</key><string>background</string>
<key>NSFileProviderServiceName</key><string></string>
</dict></array>
</dict></plist>
PLIST
cat > "$QA_MERGE/Contents/document.wflow" <<WF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>AMApplicationBuild</key><string>521</string>
<key>AMApplicationVersion</key><string>2.10</string>
<key>AMDocumentVersion</key><string>2</string>
<key>actions</key><array><dict>
  <key>action</key><dict>
    <key>AMAccepts</key><dict><key>Container</key><string>List</string><key>Optional</key><true/><key>Types</key><array><string>com.apple.cocoa.string</string></array></dict>
    <key>ActionName</key><string>Run Shell Script</string>
    <key>ActionParameters</key><dict>
      <key>COMMAND_STRING</key><string>set -e
OUT="\$(dirname "\$1")/\$(basename "\$1" .pdf)-合并-\$(date +%H%M%S).pdf"
"$CLI" merge "\$OUT" "\$@"
osascript -e "display notification \"合并完成: \$OUT\" with title \"GerbeePDF\""</string>
      <key>CheckedForUserDefaultShell</key><true/>
      <key>inputMethod</key><integer>1</integer>
      <key>shell</key><string>/bin/bash</string>
      <key>source</key><string>""</string>
    </dict>
    <key>BundleIdentifier</key><string>com.apple.RunShellScript</string>
    <key>CFBundleVersion</key><string>2.0.3</string>
    <key>CanShowSelectedItemsWhenRun</key><false/>
    <key>IsServicesAction</key><true/>
    <key>Keywords</key><array><string>Shell</string><string>Script</string></array>
    <key>Name</key><string>Run Shell Script</string>
    <key>ShowWhenRun</key><false/>
  </dict>
</dict></array>
<key>workflowMetaData</key><dict>
  <key>serviceApplicationBundleID</key><string>com.apple.finder</string>
  <key>serviceApplicationPath</key><string>/System/Library/CoreServices/Finder.app</string>
  <key>serviceInputTypeIdentifier</key><string>com.apple.Automator.fileSystemObject</string>
  <key>serviceOutputTypeIdentifier</key><string>com.apple.Automator.nothing</string>
  <key>workflowTypeIdentifier</key><string>com.apple.Automator.servicesMenu</string>
</dict>
</dict></plist>
WF

# 2) 压缩 PDF 快速操作
QA_COMPRESS="$SERVICES_DIR/GerbeePDF-压缩PDF.workflow"
rm -rf "$QA_COMPRESS"; mkdir -p "$QA_COMPRESS/Contents"
cp "$QA_MERGE/Contents/Info.plist" "$QA_COMPRESS/Contents/Info.plist"
sed -i '' 's/GerbeePDF：快速合并为 PDF/GerbeePDF：压缩 PDF/' "$QA_COMPRESS/Contents/Info.plist"
sed -i '' 's|"$CLI" merge "\$OUT" "\$@"|"$CLI" compress "\$1" --out "\$OUT"|' "$QA_MERGE/Contents/document.wflow" 2>/dev/null || true
cat > "$QA_COMPRESS/Contents/document.wflow" <<WF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>AMApplicationBuild</key><string>521</string>
<key>AMApplicationVersion</key><string>2.10</string>
<key>AMDocumentVersion</key><string>2</string>
<key>actions</key><array><dict>
  <key>action</key><dict>
    <key>AMAccepts</key><dict><key>Container</key><string>List</string><key>Optional</key><true/><key>Types</key><array><string>com.apple.cocoa.string</string></array></dict>
    <key>ActionName</key><string>Run Shell Script</string>
    <key>ActionParameters</key><dict>
      <key>COMMAND_STRING</key><string>set -e
OUT="\$(dirname "\$1")/\$(basename "\$1" .pdf)-压缩.pdf"
"$CLI" compress "\$1" --out "\$OUT"
osascript -e "display notification \"压缩完成: \$OUT\" with title \"GerbeePDF\""</string>
      <key>CheckedForUserDefaultShell</key><true/>
      <key>inputMethod</key><integer>1</integer>
      <key>shell</key><string>/bin/bash</string>
      <key>source</key><string>""</string>
    </dict>
    <key>BundleIdentifier</key><string>com.apple.RunShellScript</string>
    <key>CFBundleVersion</key><string>2.0.3</string>
    <key>CanShowSelectedItemsWhenRun</key><false/>
    <key>IsServicesAction</key><true/>
    <key>Keywords</key><array><string>Shell</string><string>Script</string></array>
    <key>Name</key><string>Run Shell Script</string>
    <key>ShowWhenRun</key><false/>
  </dict>
</dict></array>
<key>workflowMetaData</key><dict>
  <key>serviceApplicationBundleID</key><string>com.apple.finder</string>
  <key>serviceApplicationPath</key><string>/System/Library/CoreServices/Finder.app</string>
  <key>serviceInputTypeIdentifier</key><string>com.apple.Automator.fileSystemObject</string>
  <key>serviceOutputTypeIdentifier</key><string>com.apple.Automator.nothing</string>
  <key>workflowTypeIdentifier</key><string>com.apple.Automator.servicesMenu</string>
</dict>
</dict></plist>
WF

/System/Library/CoreServices/pbs -update 2>/dev/null || true
echo "已安装快速操作到 $SERVICES_DIR："
ls -d "$SERVICES_DIR"/GerbeePDF-*.workflow
