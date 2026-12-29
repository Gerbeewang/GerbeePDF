// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using GerbeePDF.Core;
using GerbeePDF.Desktop.Dialogs;

namespace GerbeePDF.Desktop.Hotkeys;

/// <summary>
/// 快捷键调度器（Windows）：
/// - 唯一本地按键入口：MainWindow.OnWindowPreviewKeyDown 调用 TryHandleKeyDown 查表；
/// - 查表命中后调用 MainWindow.DispatchCommand 执行（复用现有 Click 处理 / DispatchMoreTool）；
/// - 老板键由 MainWindow 持 GlobalHotKeyManager + WindowVisibilityController 与 CommandShortcutService.Changed 联动注册。
/// </summary>
public sealed class ShortcutDispatcher
{
    private readonly MainWindow _window;

    public ShortcutDispatcher(MainWindow window)
    {
        _window = window;
    }

    /// <summary>
    /// 本地快捷键统一查表入口。返回 true 表示已处理并应吞掉按键。
    /// 文本输入框聚焦时：仅放行标准文本编辑组合（Ctrl+A/C/V/X/Z/Y/Shift+Z 等）与普通字符；显式绑定的 Ctrl/Alt 组合仍执行。
    /// </summary>
    public bool TryHandleKeyDown(KeyEventArgs e)
    {
        var key = e.Key == Key.System ? e.SystemKey : e.Key;
        if (key is Key.LeftCtrl or Key.RightCtrl or Key.LeftAlt or Key.RightAlt
            or Key.LeftShift or Key.RightShift or Key.LWin or Key.RWin)
            return false;

        var mods = CurrentModifiers();
        var hasCtrlOrAlt = (mods & (ShortcutModifiers.Control | ShortcutModifiers.Alt)) != ShortcutModifiers.None;
        // 仅无 Ctrl/Alt 修饰时跳过顶层固定阅读交互键（W-04：允许 Ctrl+F3 / Ctrl+Space 等自定义组合）
        if (!hasCtrlOrAlt && key is Key.F11 or Key.Escape or Key.F3 or Key.Space)
            return false;

        var vk = KeyInterop.VirtualKeyFromKey(key);
        var chord = KeyCatalog.FromVirtualKey(vk, mods);
        if (chord is null) return false;
        var action = CommandShortcutService.Local.ActionFor(chord);
        if (action is null) return false;

        var inTextInput = Keyboard.FocusedElement is TextBoxBase or PasswordBox;
        if (inTextInput)
        {
            // 文本框/密码框内：标准编辑键优先文本编辑（交给控件默认处理）
            if (IsStandardTextEditingChord(chord)) return false;
            // 无 Ctrl/Alt 的组合（普通字符、仅 Shift 或 F1-F12）放行文本输入
            if (!hasCtrlOrAlt) return false;
            // 带 Ctrl/Alt 的非编辑功能键：允许执行（与注释和用户预期一致，W-14）
        }

        var def = CommandRegistry.Definition(action.Value);
        if (def is { RequiresDocument: true } && !_window.HasDocumentForShortcut)
            return false; // 无文档上下文：不执行也不吞键（交给系统默认处理）

        if (!_window.DispatchCommand(action.Value))
            return false;
        e.Handled = true;
        return true;
    }

    private static ShortcutModifiers CurrentModifiers()
    {
        var m = ShortcutModifiers.None;
        if (Keyboard.Modifiers.HasFlag(ModifierKeys.Control)) m |= ShortcutModifiers.Control;
        if (Keyboard.Modifiers.HasFlag(ModifierKeys.Alt)) m |= ShortcutModifiers.Alt;
        if (Keyboard.Modifiers.HasFlag(ModifierKeys.Shift)) m |= ShortcutModifiers.Shift;
        return m;
    }

    private static bool IsStandardTextEditingChord(KeyChord chord)
    {
        var key = chord.Key;
        var mods = chord.Modifiers;
        if (mods == ShortcutModifiers.Control && key is "A" or "C" or "V" or "X" or "Z" or "Y" or "Left" or "Right" or "Up" or "Down")
            return true;
        if (mods == (ShortcutModifiers.Control | ShortcutModifiers.Shift) && key is "Z" or "V")
            return true;
        return false;
    }
}
