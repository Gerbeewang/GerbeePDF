// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.IO;

namespace GerbeePDF.Core;

public sealed record SessionSnapshot(string PdfPath, string ActionLabel, string? Password);

/// <summary>
/// 文档会话暂存与 25 步撤销/重做管理器（1:1 对齐 macOS v0.3.5 体验）：
/// 所有原地编辑先写入独立会话快照，绝不在用户原目录散落中间垃圾文件；
/// 支持 Ctrl+Z 撤销 / Ctrl+Shift+Z 重做，最终由用户显式 Ctrl+S 保存或 Ctrl+Shift+S 另存为。
/// </summary>
public sealed class DocumentSessionManager : IDisposable
{
    public const int MaxHistoryDepth = 25;

    private string? _sessionTempDir;
    private readonly List<SessionSnapshot> _history = new();
    private int _historyIndex = -1;
    private int _savedHistoryIndex = 0;

    public string? ActiveWorkingPath => _historyIndex >= 0 && _historyIndex < _history.Count
        ? _history[_historyIndex].PdfPath
        : null;

    public string? CurrentPassword => _historyIndex >= 0 && _historyIndex < _history.Count
        ? _history[_historyIndex].Password
        : null;

    /// <summary>用户打开的原始文件（用于默认命名、拆分/导出默认目录定位）。</summary>
    public string? OutputAnchorPath { get; private set; }

    /// <summary>Ctrl+S 直接写回的目标路径；若为临时导入/加密源文档则为 null（自动走另存为）。</summary>
    public string? SaveTargetPath { get; private set; }

    public string DisplayFileName { get; private set; } = string.Empty;
    public bool SourceWasEncrypted { get; private set; }

    public bool HasDocument => ActiveWorkingPath is not null;
    public bool HasUnsavedChanges => HasDocument && _historyIndex != _savedHistoryIndex;
    public bool CanUndo => _historyIndex > 0;
    public bool CanRedo => _historyIndex >= 0 && _historyIndex < _history.Count - 1;
    public int UndoStepsAvailable => Math.Max(0, _historyIndex);
    public int RedoStepsAvailable => Math.Max(0, _history.Count - 1 - _historyIndex);
    public string? NextUndoLabel => CanUndo ? _history[_historyIndex].ActionLabel : null;
    public string? NextRedoLabel => CanRedo ? _history[_historyIndex + 1].ActionLabel : null;

    public void OpenDocument(
        string workingPdfPath,
        string? password,
        bool sourceWasEncrypted,
        string? displayName = null,
        string? outputAnchorPath = null,
        bool allowDirectSave = true,
        bool markUnsaved = false)
    {
        // 先复制到全新目录再替换旧会话：输入可能就是旧会话 AllocateTempOutputPath 产生的文件。
        var newSessionDir = Path.Combine(Path.GetTempPath(), $"gerbee-session-{Guid.NewGuid():N}");
        Directory.CreateDirectory(newSessionDir);
        var initialCopy = Path.Combine(newSessionDir, "step-000.pdf");
        try
        {
            File.Copy(workingPdfPath, initialCopy, overwrite: true);
        }
        catch
        {
            try { Directory.Delete(newSessionDir, recursive: true); } catch { }
            throw;
        }
        CleanupSessionDir();
        _sessionTempDir = newSessionDir;

        _history.Clear();
        _history.Add(new SessionSnapshot(initialCopy, "初始文档", password));
        _historyIndex = 0;
        // 新生成结果从未保存过；即使撤销回第 0 步也仍须提示保存。
        _savedHistoryIndex = markUnsaved ? -1 : 0;

        OutputAnchorPath = outputAnchorPath ?? workingPdfPath;
        DisplayFileName = string.IsNullOrWhiteSpace(displayName)
            ? Path.GetFileName(OutputAnchorPath)
            : displayName;
        SourceWasEncrypted = sourceWasEncrypted;
        SaveTargetPath = (allowDirectSave && !sourceWasEncrypted && !markUnsaved) ? workingPdfPath : null;
    }

    /// <summary>
    /// 新生成 PDF 使用独立暂存目录；OpenDocument 复制到结果标签自己的会话后即清理暂存。
    /// 失败时保留原会话，且绝不把来源文件或显式保存目标当成临时文件删除。
    /// </summary>
    public void OpenGeneratedDocument(Action<string> generate, string displayName, string? outputAnchorPath = null,
        string? password = null)
    {
        var stagingDir = Path.Combine(Path.GetTempPath(), $"gerbee-generated-{Guid.NewGuid():N}");
        Directory.CreateDirectory(stagingDir);
        try
        {
            var output = Path.Combine(stagingDir, "result.pdf");
            generate(output);
            OpenDocument(output, password, sourceWasEncrypted: false, displayName: displayName,
                outputAnchorPath: outputAnchorPath, allowDirectSave: false, markUnsaved: true);
        }
        finally
        {
            try { Directory.Delete(stagingDir, recursive: true); } catch { }
        }
    }

    /// <summary>分配一个新的临时输出路径供引擎写入，再通过 CommitEditSnapshot 提交入历史栈。</summary>
    public string AllocateTempOutputPath(string tag = "edit")
    {
        EnsureSessionDir();
        return Path.Combine(_sessionTempDir!, $"{tag}-{Guid.NewGuid():N}.pdf");
    }

    public void CommitEditSnapshot(string producedPdfPath, string actionLabel, string? newPassword = null)
    {
        if (!File.Exists(producedPdfPath))
        {
            throw new FileNotFoundException("未找到编辑生成的临时 PDF 文件。", producedPdfPath);
        }

        EnsureSessionDir();
        // 截断重做分支
        if (_historyIndex < _history.Count - 1)
        {
            for (var i = _historyIndex + 1; i < _history.Count; i++)
            {
                TryDelete(_history[i].PdfPath);
            }
            _history.RemoveRange(_historyIndex + 1, _history.Count - (_historyIndex + 1));
            if (_savedHistoryIndex > _historyIndex)
            {
                _savedHistoryIndex = -1;
            }
        }

        var snapshotPath = Path.Combine(_sessionTempDir!, $"snap-{DateTime.UtcNow.Ticks}-{Guid.NewGuid():N}.pdf");
        if (Path.GetFullPath(producedPdfPath).Equals(Path.GetFullPath(snapshotPath), StringComparison.OrdinalIgnoreCase))
        {
            // already there
        }
        else
        {
            File.Move(producedPdfPath, snapshotPath, overwrite: true);
        }

        _history.Add(new SessionSnapshot(snapshotPath, actionLabel, newPassword));
        _historyIndex = _history.Count - 1;

        // 限制历史深度不超过 MaxHistoryDepth + 1（含初始点）
        while (_history.Count > MaxHistoryDepth + 1)
        {
            TryDelete(_history[0].PdfPath);
            _history.RemoveAt(0);
            _historyIndex--;
            if (_savedHistoryIndex >= 0) _savedHistoryIndex--;
        }
    }

    public SessionSnapshot? Undo()
    {
        if (!CanUndo) return null;
        _historyIndex--;
        return _history[_historyIndex];
    }

    public SessionSnapshot? Redo()
    {
        if (!CanRedo) return null;
        _historyIndex++;
        return _history[_historyIndex];
    }

    /// <summary>保存/另存为共用入口；用户取消选择目标时不改写任何会话状态。</summary>
    public bool TrySave(bool saveAs, Func<string?> chooseDestination)
    {
        if (!HasDocument) return false;
        var destination = !saveAs && SaveTargetPath is not null ? SaveTargetPath : chooseDestination();
        if (string.IsNullOrWhiteSpace(destination)) return false;
        SaveToPath(destination);
        return true;
    }

    public void SaveToPath(string destinationPath)
    {
        if (ActiveWorkingPath is null || !File.Exists(ActiveWorkingPath))
        {
            throw new InvalidOperationException("当前没有可保存的文档。");
        }

        var dir = Path.GetDirectoryName(destinationPath);
        if (!string.IsNullOrEmpty(dir))
        {
            Directory.CreateDirectory(dir);
        }

        var temp = Path.Combine(
            string.IsNullOrEmpty(dir) ? Path.GetTempPath() : dir,
            $".gerbee-save-{Guid.NewGuid():N}.pdf");
        try
        {
            File.Copy(ActiveWorkingPath, temp, overwrite: true);
            File.Move(temp, destinationPath, overwrite: true);
        }
        finally
        {
            TryDelete(temp);
        }

        SaveTargetPath = destinationPath;
        OutputAnchorPath = destinationPath;
        DisplayFileName = Path.GetFileName(destinationPath);
        SourceWasEncrypted = false;
        _savedHistoryIndex = _historyIndex;
    }

    public void Close()
    {
        _history.Clear();
        _historyIndex = -1;
        _savedHistoryIndex = 0;
        OutputAnchorPath = null;
        SaveTargetPath = null;
        DisplayFileName = string.Empty;
        SourceWasEncrypted = false;
        CleanupSessionDir();
    }

    private void EnsureSessionDir()
    {
        if (string.IsNullOrEmpty(_sessionTempDir) || !Directory.Exists(_sessionTempDir))
        {
            _sessionTempDir = Path.Combine(Path.GetTempPath(), $"gerbee-session-{Guid.NewGuid():N}");
            Directory.CreateDirectory(_sessionTempDir);
        }
    }

    private void CleanupSessionDir()
    {
        if (!string.IsNullOrEmpty(_sessionTempDir) && Directory.Exists(_sessionTempDir))
        {
            try { Directory.Delete(_sessionTempDir, recursive: true); } catch { }
        }
        _sessionTempDir = null;
    }

    private static void TryDelete(string path)
    {
        try
        {
            if (File.Exists(path)) File.Delete(path);
        }
        catch { }
    }

    public void Dispose() => CleanupSessionDir();
}
