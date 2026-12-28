// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using GerbeePDF.Core;
using GerbeePDF.Desktop.Dialogs;

namespace GerbeePDF.Desktop.Hotkeys;

/// <summary>MoreToolAction（40 项）↔ CommandId 双向映射：保证「更多」面板每个工具都有可绑定快捷键的动作。</summary>
public static class MoreToolShortcutMap
{
    public static bool TryMap(CommandId id, out MoreToolAction action)
    {
        switch (id)
        {
            case CommandId.EditTextToggle: action = MoreToolAction.EditText; return true;
            case CommandId.MoreFormsAndStamp: action = MoreToolAction.FormsAndStamp; return true;
            case CommandId.MoreWatermark: action = MoreToolAction.Watermark; return true;
            case CommandId.MoreHeaderFooter: action = MoreToolAction.HeaderFooter; return true;
            case CommandId.MoreBookmark: action = MoreToolAction.Bookmarks; return true;
            case CommandId.MoreFlatten: action = MoreToolAction.Flatten; return true;
            case CommandId.MoreCrop: action = MoreToolAction.Crop; return true;
            case CommandId.MorePageSize: action = MoreToolAction.PageSize; return true;
            case CommandId.MoreNUp: action = MoreToolAction.NUp; return true;
            case CommandId.MoreBooklet: action = MoreToolAction.Booklet; return true;
            case CommandId.MorePoster: action = MoreToolAction.Poster; return true;
            case CommandId.MoreHalve: action = MoreToolAction.Halve; return true;
            case CommandId.MoreColor: action = MoreToolAction.ColorConvert; return true;
            case CommandId.MoreEncryptDecrypt: action = MoreToolAction.EncryptDecrypt; return true;
            case CommandId.MoreRedact: action = MoreToolAction.Redact; return true;
            case CommandId.MoreClearMetadata: action = MoreToolAction.ClearMetadata; return true;
            case CommandId.MoreEditMetadata: action = MoreToolAction.EditMetadata; return true;
            case CommandId.MoreOcr: action = MoreToolAction.Ocr; return true;
            case CommandId.MoreExportWord: action = MoreToolAction.ExportWord; return true;
            case CommandId.FileImportDocument: action = MoreToolAction.ImportDocument; return true;
            case CommandId.AppCompare: action = MoreToolAction.Compare; return true;
            case CommandId.FileRepair: action = MoreToolAction.Repair; return true;
            case CommandId.MoreExtractImages: action = MoreToolAction.ExtractEmbeddedImages; return true;
            case CommandId.MoreVolume: action = MoreToolAction.AnalyzeElements; return true;
            case CommandId.AppBatchWorkflow: action = MoreToolAction.Workflow; return true;
            case CommandId.AppExplorerMenu: action = MoreToolAction.ExplorerMenu; return true;
            case CommandId.MoreInterleave: action = MoreToolAction.Interleave; return true;
            case CommandId.MoreBleed: action = MoreToolAction.Bleed; return true;
            case CommandId.MoreOutline: action = MoreToolAction.Outline; return true;
            case CommandId.MoreStraddleSeal: action = MoreToolAction.StraddleSeal; return true;
            case CommandId.MoreBatchStamp: action = MoreToolAction.BatchStamp; return true;
            case CommandId.MoreInvoicePack: action = MoreToolAction.InvoicePack; return true;
            case CommandId.MoreMarkdownExport: action = MoreToolAction.MarkdownExport; return true;
            case CommandId.MoreStructuredData: action = MoreToolAction.StructuredData; return true;
            case CommandId.FileRename: action = MoreToolAction.RenameByContent; return true;
            case CommandId.MoreRenameFromList: action = MoreToolAction.RenameFromList; return true;
            case CommandId.AppAiAssistant: action = MoreToolAction.AiAssistant; return true;
            case CommandId.MoreAppearance: action = MoreToolAction.Appearance; return true;
            case CommandId.AppBatchWorkflowV1: action = MoreToolAction.BatchWorkflowV1; return true;
            case CommandId.MoreRepairV1: action = MoreToolAction.RepairV1; return true;
            default:
                action = default;
                return false;
        }
    }

    public static bool TryMap(MoreToolAction action, out CommandId id)
    {
        id = default;
        foreach (var candidate in Enum.GetValues<CommandId>())
        {
            if (TryMap(candidate, out var mapped) && mapped == action)
            {
                id = candidate;
                return true;
            }
        }
        return false;
    }

    /// <summary>「更多」面板卡片提示文本（含已绑定快捷键）。</summary>
    public static string? ShortcutHint(MoreToolAction action)
    {
        if (!TryMap(action, out var id)) return null;
        var chord = CommandShortcutService.Local.Binding(id);
        return chord?.DisplayString;
    }
}
