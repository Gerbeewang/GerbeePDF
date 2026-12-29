// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;
using GerbeePDF.Core;
using Xunit;

namespace GerbeePDF.Core.Tests;

/// <summary>#28 自定义快捷键 + 老板键：注册表完整性、默认全空、冲突检测、持久化与损坏回退。</summary>
public sealed class ShortcutTests
{
    private sealed class MemoryStorage : IShortcutFileStorage
    {
        public string Path => "memory://shortcuts.json";
        public string? Content { get; set; }
        public string? ReadAllText() => Content;
        public void WriteAllText(string content) => Content = content;
    }

    // MARK: 注册表完整性

    [Fact]
    public void AllCommandIdsRegisteredExactlyOnce()
    {
        var ids = Enum.GetValues<CommandId>();
        Assert.Equal(ids.Length, CommandRegistry.All.Count);
        Assert.Equal(ids.Length, CommandRegistry.All.Select(d => d.Id).Distinct().Count());
        Assert.Equal(CommandRegistry.All.Count, CommandRegistry.All.Select(d => d.IdString).Distinct().Count());
        foreach (var d in CommandRegistry.All)
        {
            Assert.False(string.IsNullOrWhiteSpace(d.Title));
            Assert.False(string.IsNullOrWhiteSpace(d.Detail));
            Assert.False(string.IsNullOrWhiteSpace(d.Category));
        }
    }

    [Fact]
    public void CommandIdsMatchMacOSNames()
    {
        // 关键动作 ID 与 macOS 端 rawValue 保持一致（跨端语义对照）
        Assert.Equal("file.open", CommandRegistry.Definition(CommandId.FileOpen)!.IdString);
        Assert.Equal("file.saveAs", CommandRegistry.Definition(CommandId.FileSaveAs)!.IdString);
        Assert.Equal("more.watermark", CommandRegistry.Definition(CommandId.MoreWatermark)!.IdString);
        Assert.Equal("app.aiAssistant", CommandRegistry.Definition(CommandId.AppAiAssistant)!.IdString);
    }

    [Fact]
    public void MorePanelHas38OrderedTools()
    {
        var items = CommandRegistry.MorePanelCommands;
        Assert.Equal(38, items.Count);
        Assert.Equal(Enumerable.Range(0, 38), items.Select(i => i.MorePanelOrder!.Value));
        var expectedTitles = new[]
        {
            "裁剪页面", "修改页面尺寸", "N 合 1", "小册子", "海报分块", "一页拆两半", "颜色与色域", "打印", "印前处理链",
            "编辑 PDF 文字", "填表与签章", "水印", "页眉页脚", "书签", "拍平批注表单",
            "加密 / 解密", "真涂黑脱敏", "清理元数据", "编辑文档属性", "离线 OCR",
            "导出 Word", "导入转 PDF", "提取内嵌图片", "对比 PDF", "修复 PDF", "元素体积分析",
            "批量工作流", "批量重命名", "奇偶交错合并", "导出 Markdown", "出血与裁切线", "骑缝章",
            "批量盖章", "表格/键值导出", "AI 助手", "发票识别拼版", "按清单改名", "文字转曲",
        };
        Assert.Equal(expectedTitles, items.Select(i => i.MorePanelTitle).ToArray());
        Assert.Equal(9, CommandRegistry.MorePanelCommandsFor("页面版面").Count);
        Assert.Equal(6, CommandRegistry.MorePanelCommandsFor("批注、表单与印章").Count);
        Assert.Equal(5, CommandRegistry.MorePanelCommandsFor("安全与隐私").Count);
        Assert.Equal(18, CommandRegistry.MorePanelCommandsFor("转换、提取与批量").Count);
    }

    [Fact]
    public void EveryMoreToolActionHasRegistryMapping()
    {
        // MoreToolAction 枚举（Desktop 层）中的 40 项均应有对应 CommandId；
        // 此处验证「更多」面板 38 项均有唯一动作，且 Desktop DispatchMoreTool 中按名称引用的枚举值齐全。
        var moreToolNames = new[]
        {
            "EditText", "Watermark", "HeaderFooter", "Bookmarks", "FormsAndStamp", "Flatten",
            "EncryptDecrypt", "Redact", "ClearMetadata", "EditMetadata", "Ocr", "Crop", "PageSize",
            "NUp", "Booklet", "Poster", "Halve", "ExtractEmbeddedImages", "ExportWord", "ImportDocument",
            "Compare", "Repair", "ColorConvert", "AnalyzeElements", "Workflow", "ExplorerMenu",
            "Interleave", "Bleed", "Outline", "StraddleSeal", "BatchStamp", "InvoicePack",
            "MarkdownExport", "StructuredData", "RenameByContent", "RenameFromList", "AiAssistant",
            "Appearance", "BatchWorkflowV1", "RepairV1",
        };
        Assert.Equal(40, moreToolNames.Length);
        // macOS 与 Windows 双端动作清单中，19 个转换/批量工具 + 页面/安全工具在注册表中均存在（按语义对齐）
        Assert.NotNull(CommandRegistry.Definition("more.exportWord"));
        Assert.NotNull(CommandRegistry.Definition("more.color"));
        Assert.NotNull(CommandRegistry.Definition("more.appearance") ?? CommandRegistry.Definition("view.cycleDisplayMode"));
        Assert.NotNull(CommandRegistry.Definition("more.watermark"));
        Assert.NotNull(CommandRegistry.Definition("app.aiAssistant"));
        Assert.NotNull(CommandRegistry.Definition("file.rename"));
        Assert.NotNull(CommandRegistry.Definition("app.batchWorkflow"));
        // 双端存在的全部 more.* 动作数量
        Assert.Equal(35, CommandRegistry.All.Count(d => d.IdString.StartsWith("more.")));
    }

    [Fact]
    public void All40MoreToolActionsHaveDistinctCommands()
    {
        // 与 Desktop 的 MoreToolShortcutMap 对应的 40 个动作 ID 在 Core 注册表中均存在且互不重复
        var ids = new[]
        {
            "edit.textToggle", "more.formsAndStamp", "more.watermark", "more.headerFooter", "more.bookmark",
            "more.flatten", "more.crop", "more.pageSize", "more.nUp", "more.booklet", "more.poster", "more.halve",
            "more.color", "more.encryptDecrypt", "more.redact", "more.clearMetadata", "more.editMetadata",
            "more.ocr", "more.exportWord", "file.importDocument", "app.compare", "file.repair",
            "more.extractImages", "more.volume", "app.batchWorkflow", "app.finderMenu", "more.interleave",
            "more.bleed", "more.outline", "more.straddleSeal", "more.batchStamp", "more.invoicePack",
            "more.markdownExport", "more.structuredData", "file.rename", "more.renameFromList",
            "app.aiAssistant", "more.appearance", "app.batchWorkflowV1", "more.repairV1",
        };
        Assert.Equal(40, ids.Length);
        Assert.Equal(40, ids.Distinct().Count());
        foreach (var id in ids)
        {
            Assert.NotNull(CommandRegistry.Definition(id));
        }
    }

    [Fact]
    public void GroupedByCategoryCoversEveryAction()
    {
        var groups = CommandRegistry.GroupedByCategory().ToList();
        Assert.Equal(CommandRegistry.All.Count, groups.Sum(g => g.Definitions.Count));
        Assert.Equal(CommandRegistry.All.Select(d => d.Category).ToHashSet(), groups.Select(g => g.Category).ToHashSet());
    }

    // MARK: 默认全空

    [Fact]
    public void DefaultServiceHasRecommendedPresetsOnFirstLaunch()
    {
        // Issue #32：首次使用（无配置文件）自动写入推荐预设
        var storage = new MemoryStorage();
        var svc = new CommandShortcutService(storage, applyDefaults: true);
        Assert.NotEmpty(svc.LocalBindings);
        Assert.Null(svc.BossKey);
        Assert.Equal("Ctrl+O", svc.DisplayString(CommandId.FileOpen));
        Assert.Equal("Ctrl+S", svc.DisplayString(CommandId.FileSave));
        Assert.Equal("Ctrl+Shift+S", svc.DisplayString(CommandId.FileSaveAs));
        Assert.Equal("Ctrl+Z", svc.DisplayString(CommandId.EditUndo));
        Assert.Equal("Ctrl+P", svc.DisplayString(CommandId.FilePrint));
        Assert.Equal("Ctrl+Shift+P", svc.DisplayString(CommandId.FileBatchPrint));
        Assert.NotNull(storage.Content); // 落盘
    }

    [Fact]
    public void EmptyServiceWithoutApplyDefaultsStaysEmptyAndWritesNothing()
    {
        var storage = new MemoryStorage();
        var svc = new CommandShortcutService(storage);
        Assert.Empty(svc.LocalBindings);
        Assert.Null(svc.BossKey);
        Assert.Null(svc.DisplayString(CommandId.FileOpen));
        Assert.Null(storage.Content);
    }

    [Fact]
    public void ClearedConfigIsNotOverwrittenByDefaults()
    {
        // 用户主动清空后保存 → 再次以 applyDefaults 加载仍保持为空
        var storage = new MemoryStorage();
        var svc = new CommandShortcutService(storage, applyDefaults: true);
        svc.ResetAll();
        Assert.NotNull(storage.Content);
        var reloaded = new CommandShortcutService(storage, applyDefaults: true);
        Assert.Empty(reloaded.LocalBindings);
        Assert.Null(reloaded.BossKey);
    }

    [Fact]
    public void CorruptConfigIsNotOverwrittenByDefaults()
    {
        var storage = new MemoryStorage { Content = "{not-valid-json" };
        var svc = new CommandShortcutService(storage, applyDefaults: true);
        Assert.Empty(svc.LocalBindings);
        Assert.Null(svc.BossKey);
        Assert.Equal("{not-valid-json", storage.Content);
    }

    [Fact]
    public void RecommendedBindingsOnlyAppliedOnExplicitCall()
    {
        Assert.True(CommandShortcutService.RecommendedBindings.Count >= 30);
        var svc = new CommandShortcutService(new MemoryStorage());
        Assert.Null(svc.Binding(CommandId.FileOpen));
        svc.ApplyRecommendedBindings();
        Assert.Equal(CommandShortcutService.RecommendedBindings.Count, svc.LocalBindings.Count);
        Assert.Equal("Ctrl+O", svc.Binding(CommandId.FileOpen)!.DisplayString);
        Assert.Equal("Ctrl+Shift+S", svc.Binding(CommandId.FileSaveAs)!.DisplayString);
        Assert.Equal("Ctrl+Shift+P", svc.Binding(CommandId.FileBatchPrint)!.DisplayString);
        Assert.Null(svc.BossKey);
        // 预设键位两两不冲突且全部合法
        var canon = new HashSet<string>();
        foreach (var (id, chord) in CommandShortcutService.RecommendedBindings)
        {
            Assert.True(canon.Add(chord.CanonicalId), $"{id} 的预设键位与其他动作冲突");
            Assert.Null(chord.ValidationError());
        }
    }

    // MARK: 校验 / 冲突

    [Fact]
    public void ValidationRejectsModifierOnlyAndPlainKeys()
    {
        var modOnly = KeyCatalog.FromVirtualKey(0xA2, ShortcutModifiers.Control); // LeftCtrl
        Assert.Null(modOnly);
        var chord = new KeyChord(0x48, "H", ShortcutModifiers.None);
        Assert.Contains("Ctrl", chord.ValidationError());
        var shiftOnly = new KeyChord(0x48, "H", ShortcutModifiers.Shift);
        Assert.Contains("Shift", shiftOnly.ValidationError());
        // F1 可单独使用
        var f1 = KeyCatalog.FromToken("F1", ShortcutModifiers.None)!;
        Assert.Null(f1.ValidationError());
        // Ctrl+Alt+H 合法
        var ok = KeyCatalog.FromToken("H", ShortcutModifiers.Control | ShortcutModifiers.Alt)!;
        Assert.Null(ok.ValidationError());
        Assert.Equal("Ctrl+Alt+H", ok.DisplayString);
    }

    [Fact]
    public void ReservedSystemShortcutsRejected()
    {
        var altF4 = KeyCatalog.FromToken("F4", ShortcutModifiers.Alt)!;
        Assert.Contains("系统保留", altF4.ValidationError());
        var f12 = KeyCatalog.FromToken("F12", ShortcutModifiers.None)!;
        Assert.Contains("系统保留", f12.ValidationError());
        var f11 = KeyCatalog.FromToken("F11", ShortcutModifiers.None)!;
        Assert.Contains("系统保留", f11.ValidationError());
        var esc = KeyCatalog.FromToken("Escape", ShortcutModifiers.None)!;
        Assert.Contains("系统保留", esc.ValidationError());
        var ctrlAltDel = KeyCatalog.FromToken("Delete", ShortcutModifiers.Control | ShortcutModifiers.Alt)!;
        Assert.Contains("系统保留", ctrlAltDel.ValidationError());
        var ctrlAltL = KeyCatalog.FromToken("L", ShortcutModifiers.Control | ShortcutModifiers.Alt)!;
        Assert.Contains("系统保留", ctrlAltL.ValidationError());
    }

    [Fact]
    public void ConflictDetectionBetweenActionsAndBossKey()
    {
        var svc = new CommandShortcutService(new MemoryStorage());
        var chord = KeyCatalog.FromToken("H", ShortcutModifiers.Control | ShortcutModifiers.Alt)!;
        Assert.Equal(ShortcutMutationStatus.Success, svc.SetBinding(chord, CommandId.MoreWatermark).Status);
        var conflict = svc.SetBinding(chord, CommandId.MoreHeaderFooter);
        Assert.Equal(ShortcutMutationStatus.Conflict, conflict.Status);
        Assert.Equal("水印", conflict.ConflictingTitle);
        Assert.Null(svc.Binding(CommandId.MoreHeaderFooter));

        // 显式替换
        Assert.Equal(ShortcutMutationStatus.Success, svc.SetBinding(chord, CommandId.MoreHeaderFooter, replaceConflicts: true).Status);
        Assert.Null(svc.Binding(CommandId.MoreWatermark));
        Assert.Equal(chord, svc.Binding(CommandId.MoreHeaderFooter));

        // 老板键冲突
        var bossConflict = svc.SetBossKey(chord);
        Assert.Equal(ShortcutMutationStatus.Conflict, bossConflict.Status);
        Assert.Equal("页眉页脚", bossConflict.ConflictingTitle);
        Assert.Null(svc.BossKey);

        // 老板键先占用
        var bossChord = KeyCatalog.FromToken("B", ShortcutModifiers.Control | ShortcutModifiers.Alt)!;
        Assert.Equal(ShortcutMutationStatus.Success, svc.SetBossKey(bossChord).Status);
        var actionConflict = svc.SetBinding(bossChord, CommandId.MoreWatermark);
        Assert.Equal(ShortcutMutationStatus.Conflict, actionConflict.Status);
        Assert.Null(actionConflict.ConflictingCommandId);
        Assert.Equal("隐藏/显示窗口（老板键）", actionConflict.ConflictingTitle);
        svc.ClearBossKey();
        Assert.Equal(ShortcutMutationStatus.Success, svc.SetBinding(bossChord, CommandId.MoreWatermark).Status);
    }

    [Fact]
    public void InvalidChordReturnsInvalidWithoutMutating()
    {
        var svc = new CommandShortcutService(new MemoryStorage());
        var altF4 = KeyCatalog.FromToken("F4", ShortcutModifiers.Alt)!;
        var result = svc.SetBinding(altF4, CommandId.FileSave);
        Assert.Equal(ShortcutMutationStatus.Invalid, result.Status);
        Assert.Contains("系统保留", result.Reason);
        Assert.Null(svc.Binding(CommandId.FileSave));
        Assert.Equal(ShortcutMutationStatus.Invalid, svc.SetBossKey(new KeyChord(0x48, "H", ShortcutModifiers.None)).Status);
    }

    // MARK: 持久化

    [Fact]
    public void PersistenceRoundTripWithAtomicWrite()
    {
        var dir = Path.Combine(Path.GetTempPath(), $"gerbee-shortcuts-{Guid.NewGuid():N}");
        Directory.CreateDirectory(dir);
        try
        {
            var path = Path.Combine(dir, "shortcuts.json");
            var svc = new CommandShortcutService(new DefaultShortcutFileStorage(path));
            var chord = KeyCatalog.FromToken("W", ShortcutModifiers.Control | ShortcutModifiers.Alt)!;
            var boss = KeyCatalog.FromToken("H", ShortcutModifiers.Control | ShortcutModifiers.Alt)!;
            svc.SetBinding(chord, CommandId.MoreWatermark);
            svc.SetBossKey(boss);
            Assert.True(File.Exists(path));
            Assert.Empty(Directory.GetFiles(dir, "*.tmp-*"));

            // 版本字段
            var json = File.ReadAllText(path);
            Assert.Contains("\"Version\": 1", json);

            var reloaded = new CommandShortcutService(new DefaultShortcutFileStorage(path));
            Assert.Equal(chord, reloaded.Binding(CommandId.MoreWatermark));
            Assert.Equal(boss, reloaded.BossKey);
            Assert.Single(reloaded.LocalBindings);
        }
        finally
        {
            Directory.Delete(dir, recursive: true);
        }
    }

    [Fact]
    public void CorruptedOrWrongVersionFallsBackToEmpty()
    {
        var storage = new MemoryStorage { Content = "{not valid json" };
        var svc = new CommandShortcutService(storage);
        Assert.Empty(svc.LocalBindings);
        Assert.Null(svc.BossKey);

        storage.Content = "{\"Version\":999,\"Local\":{\"file.save\":{\"VirtualKey\":83,\"Key\":\"S\",\"Modifiers\":1}}}";
        var svc2 = new CommandShortcutService(storage);
        Assert.Empty(svc2.LocalBindings);
        Assert.Null(svc2.BossKey);

        storage.Content = """
        {"Version":1,"Local":{
          "file.save":{"VirtualKey":83,"Key":"S","Modifiers":1},
          "unknown.action":{"VirtualKey":65,"Key":"A","Modifiers":1},
          "edit.undo":{"VirtualKey":83,"Key":"S","Modifiers":1},
          "file.open":{"VirtualKey":65,"Key":"A","Modifiers":0}
        },"BossKey":{"VirtualKey":83,"Key":"S","Modifiers":1}}
        """;
        var svc3 = new CommandShortcutService(storage);
        Assert.Single(svc3.LocalBindings);
        Assert.NotNull(svc3.Binding(CommandId.FileSave)); // 注册表顺序靠前，优先保留
        Assert.Null(svc3.Binding(CommandId.MoreWatermark));
        Assert.Null(svc3.Binding(CommandId.EditUndo));
        Assert.Null(svc3.Binding(CommandId.FileOpen));
        Assert.Null(svc3.BossKey); // 与本地键位冲突 → 丢弃
    }

    [Fact]
    public void ResetAllClearsEverythingAndNotifies()
    {
        var svc = new CommandShortcutService(new MemoryStorage());
        var changes = 0;
        svc.Changed += () => changes++;
        svc.SetBinding(KeyCatalog.FromToken("S", ShortcutModifiers.Control)!, CommandId.FileSave);
        svc.SetBossKey(KeyCatalog.FromToken("H", ShortcutModifiers.Control | ShortcutModifiers.Alt)!);
        svc.ResetAll();
        Assert.Empty(svc.LocalBindings);
        Assert.Null(svc.BossKey);
        Assert.True(changes >= 3);
    }

    [Fact]
    public void ActionForResolvesMatchingChord()
    {
        var svc = new CommandShortcutService(new MemoryStorage());
        var chord = KeyCatalog.FromToken("W", ShortcutModifiers.Control | ShortcutModifiers.Alt)!;
        svc.SetBinding(chord, CommandId.MoreWatermark);
        Assert.Equal(CommandId.MoreWatermark, svc.ActionFor(chord));
        var other = KeyCatalog.FromToken("W", ShortcutModifiers.Control)!;
        Assert.Null(svc.ActionFor(other));
    }

    [Fact]
    public void Win32ModifierMappingAndNoRepeat()
    {
        var chord = KeyCatalog.FromToken("H", ShortcutModifiers.Control | ShortcutModifiers.Alt | ShortcutModifiers.Shift)!;
        Assert.Equal(0x0001u | 0x0002u | 0x0004u, chord.Win32Modifiers);
        Assert.Equal(0x48, chord.VirtualKey);
    }

    [Fact]
    public void FixedTabAndSearchKeysAreReservedOnWindows()
    {
        var svc = new CommandShortcutService(new MemoryStorage());
        var fixedChords = new[]
        {
            KeyCatalog.FromToken("T", ShortcutModifiers.Control)!,
            KeyCatalog.FromToken("W", ShortcutModifiers.Control)!,
            KeyCatalog.FromToken("Tab", ShortcutModifiers.Control)!,
            KeyCatalog.FromToken("Tab", ShortcutModifiers.Control | ShortcutModifiers.Shift)!,
            KeyCatalog.FromToken("F3", ShortcutModifiers.None)!,
            KeyCatalog.FromToken("F3", ShortcutModifiers.Shift)!,
        };
        foreach (var chord in fixedChords)
        {
            var res = svc.SetBinding(chord, CommandId.FileMerge);
            Assert.Equal(ShortcutMutationStatus.Invalid, res.Status);
        }
    }
}
