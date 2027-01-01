// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
using System.Globalization;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using GerbeePDF.Core;

namespace GerbeePDF.Desktop.Controls;

/// <summary>
/// 原生输入控件只负责文本、剪贴板与 IME；保像素时完全透明，选区/光标使用原扫描字符框。
/// 所有模型修改均携带真实 UTF16 range，不从修改后的字符串猜测重复字的身份。
/// </summary>
internal sealed class ScannedInlineTextEditor : Grid
{
    private readonly EditableTextBlock _block;
    private readonly double _pageWidthPt;
    private readonly double _pageHeightPt;
    private readonly Action _beforeEdit;
    private readonly Action _edited;
    private readonly Action<string> _rejected;
    private readonly Func<bool, bool> _undo;
    private readonly SelectionSurface _selectionSurface;
    private readonly DispatcherTimer _caretTimer;
    private bool _updatingInput;
    private bool _settingSelection;
    private bool _composing;
    private bool _dragSelecting;
    private bool _caretVisible = true;
    private bool _caretAfterPrevious;
    private int _selectionAnchor;
    private int _selectionFocus;
    private (string Text, int Start, int Length)? _pendingInputRange;
    private double _pxScale;
    private Point _originDisplay;

    internal TextBox Input { get; }

    internal ScannedInlineTextEditor(EditableTextBlock block, double pageWidthPt, double pageHeightPt,
        Action beforeEdit, Action edited, Action<string> rejected, Func<bool, bool> undo)
    {
        _block = block;
        _pageWidthPt = pageWidthPt;
        _pageHeightPt = pageHeightPt;
        _beforeEdit = beforeEdit;
        _edited = edited;
        _rejected = rejected;
        _undo = undo;
        Background = Brushes.Transparent;
        ClipToBounds = false;
        Input = new TextBox
        {
            Text = block.EditedText,
            Background = Brushes.Transparent,
            BorderThickness = new Thickness(0),
            Padding = new Thickness(2, 1, 8, 1),
            AcceptsReturn = true,
            TextWrapping = TextWrapping.Wrap,
            VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
            IsUndoEnabled = false,
            Cursor = Cursors.IBeam
        };
        Children.Add(Input);
        _selectionSurface = new SelectionSurface(this) { IsHitTestVisible = false };
        Children.Add(_selectionSurface);

        Input.PreviewKeyDown += OnPreviewKeyDown;
        Input.PreviewTextInput += (_, _) => { CaptureInputRange(); _composing = false; };
        TextCompositionManager.AddPreviewTextInputStartHandler(Input, (_, _) => { CaptureInputRange(); _composing = true; });
        TextCompositionManager.AddPreviewTextInputUpdateHandler(Input, (_, _) => _composing = true);
        DataObject.AddPastingHandler(Input, (_, _) => CaptureInputRange());
        CommandManager.AddPreviewExecutedHandler(Input, (_, e) =>
        {
            if (e.Command == ApplicationCommands.Cut || e.Command == ApplicationCommands.Paste
                || e.Command == EditingCommands.Delete || e.Command == EditingCommands.Backspace)
                CaptureInputRange();
        });
        Input.TextChanged += OnTextChanged;
        Input.SelectionChanged += (_, _) =>
        {
            if (!_settingSelection)
            {
                _selectionFocus = Input.CaretIndex;
                _selectionAnchor = _selectionFocus == Input.SelectionStart
                    ? Input.SelectionStart + Input.SelectionLength : Input.SelectionStart;
            }
            RestartCaret();
        };
        Input.PreviewMouseLeftButtonDown += OnMouseDown;
        Input.PreviewMouseMove += OnMouseMove;
        Input.PreviewMouseLeftButtonUp += (_, e) =>
        {
            if (!_dragSelecting) return;
            _dragSelecting = false;
            Input.ReleaseMouseCapture();
            e.Handled = true;
        };
        Input.LostMouseCapture += (_, _) => _dragSelecting = false;
        _caretTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(530) };
        _caretTimer.Tick += (_, _) => { _caretVisible = !_caretVisible; _selectionSurface.InvalidateVisual(); };
        Input.GotKeyboardFocus += (_, _) => { _caretTimer.Start(); RestartCaret(); };
        Input.LostKeyboardFocus += (_, _) => { _caretTimer.Stop(); _selectionSurface.InvalidateVisual(); };
        Unloaded += (_, _) => _caretTimer.Stop();
    }

    internal void RefreshAppearance(double pxScale, Point originDisplay, double widthPx)
    {
        _pxScale = pxScale;
        _originDisplay = originDisplay;
        Width = Math.Max(48, widthPx);
        MinHeight = Math.Max(20, (_block.EditedBoundsDisplay.Height + 4) * pxScale);
        Input.MinHeight = MinHeight;
        Input.FontFamily = new FontFamily(_block.SelectedFamilyName);
        Input.FontWeight = _block.IsBold ? FontWeights.Bold : FontWeights.Normal;
        Input.FontStyle = _block.IsItalic ? FontStyles.Italic : FontStyles.Normal;
        Input.FontSize = Math.Max(4, _block.FontSize * pxScale);
        var rgba = _block.ColorRgba;
        Input.Foreground = new SolidColorBrush(Color.FromArgb(
            (byte)Math.Clamp((rgba.Length > 3 ? rgba[3] : 1) * 255, 0, 255),
            (byte)Math.Clamp(rgba[0] * 255, 0, 255), (byte)Math.Clamp(rgba[1] * 255, 0, 255),
            (byte)Math.Clamp(rgba[2] * 255, 0, 255)));
        // Opacity 不影响原生输入、焦点、剪贴板或 IME，但能连同原生光标/选区一起隐藏。
        Input.Opacity = _block.PreservesScannedPixels ? 0 : 1;
        _selectionSurface.Visibility = _block.PreservesScannedPixels ? Visibility.Visible : Visibility.Collapsed;
        RestartCaret();
    }

    internal void SelectAtDisplayPoint(Point displayPoint, bool extendSelection = false)
    {
        int index = _block.NearestUtf16InsertionIndex(displayPoint.X, displayPoint.Y);
        var boxes = _block.CurrentCharacterBoundsDisplay;
        _caretAfterPrevious = index > 0 && (index >= boxes.Count
            || Math.Abs(displayPoint.X - boxes[index - 1].X - boxes[index - 1].Width)
                < Math.Abs(displayPoint.X - boxes[index].X));
        if (!extendSelection) _selectionAnchor = index;
        SetSelection(_selectionAnchor, index);
    }

    private void CaptureInputRange() =>
        _pendingInputRange = (_block.EditedText, Input.SelectionStart, Input.SelectionLength);

    private void OnPreviewKeyDown(object sender, KeyEventArgs e)
    {
        var modifiers = Keyboard.Modifiers;
        bool control = (modifiers & ModifierKeys.Control) != 0;
        bool shift = (modifiers & ModifierKeys.Shift) != 0;
        if (control && (e.Key == Key.Z || e.Key == Key.Y))
        {
            e.Handled = true;
            _undo(e.Key == Key.Y || shift);
            return;
        }
        CaptureInputRange();
        if (_composing || (modifiers & (ModifierKeys.Alt | ModifierKeys.Windows)) != 0) return;

        // 直接提交删除范围：AAA 中删首/中/末 A，以及组合字/代理对均不依赖 TextChanged 合并策略。
        if ((e.Key == Key.Back || e.Key == Key.Delete) && !control && !(shift && e.Key == Key.Delete))
        {
            int start = Input.SelectionStart;
            int end = start + Input.SelectionLength;
            if (start == end)
            {
                if (e.Key == Key.Back) start = EditableTextBlock.PreviousTextElementBoundary(_block.EditedText, start);
                else end = EditableTextBlock.NextTextElementBoundary(_block.EditedText, end);
            }
            NormalizeRange(ref start, ref end);
            e.Handled = true;
            if (end > start) ApplyDirectEdit(start, end - start, string.Empty);
            return;
        }

        if (!_block.PreservesScannedPixels || control) return;
        if (e.Key is not (Key.Left or Key.Right or Key.Home or Key.End)) return;
        int caret = _selectionFocus;
        if (!shift && Input.SelectionLength > 0 && e.Key is Key.Left or Key.Right)
            caret = e.Key == Key.Left ? Input.SelectionStart : Input.SelectionStart + Input.SelectionLength;
        else
            caret = e.Key switch
            {
                Key.Left => EditableTextBlock.PreviousTextElementBoundary(_block.EditedText, caret),
                Key.Right => EditableTextBlock.NextTextElementBoundary(_block.EditedText, caret),
                Key.Home => 0,
                _ => _block.EditedText.Length
            };
        if (!shift) _selectionAnchor = caret;
        _caretAfterPrevious = e.Key is Key.Right or Key.End;
        SetSelection(_selectionAnchor, caret);
        e.Handled = true;
    }

    private void NormalizeRange(ref int start, ref int end)
    {
        if (!EditableTextBlock.IsTextElementBoundary(_block.EditedText, start))
            start = EditableTextBlock.PreviousTextElementBoundary(_block.EditedText, start);
        if (!EditableTextBlock.IsTextElementBoundary(_block.EditedText, end))
            end = EditableTextBlock.NextTextElementBoundary(_block.EditedText, end);
    }

    private void ApplyDirectEdit(int start, int length, string replacement)
    {
        var changes = new[] { (Start: start, Length: length, Replacement: replacement) };
        if (!ValidateChanges(changes, out var error)) { _rejected(error); return; }
        _beforeEdit();
        _block.ReplaceTextInUtf16Range(start, length, replacement);
        _pendingInputRange = null;
        _updatingInput = true;
        try { Input.Text = _block.EditedText; }
        finally { _updatingInput = false; }
        _caretAfterPrevious = true;
        SetSelection(start + replacement.Length, start + replacement.Length);
        _edited();
    }

    private void OnTextChanged(object sender, TextChangedEventArgs e)
    {
        if (_updatingInput || string.Equals(_block.EditedText, Input.Text, StringComparison.Ordinal)) return;
        // WPF TextChange.Offset 是变更后坐标；扣除前序 delta 得到同一旧草稿的坐标，逆序应用。
        // 即使一次粘贴/IME 提交包含多个 change，也不以字符串的相同前后缀猜删了哪个重复字。
        var changes = new List<(int Start, int Length, string Replacement)>();
        int delta = 0;
        bool valid = true;
        foreach (var c in e.Changes.OrderBy(c => c.Offset))
        {
            int start = c.Offset - delta;
            if (start < 0 || c.Offset < 0 || c.AddedLength < 0 || c.Offset > Input.Text.Length - c.AddedLength)
            { valid = false; break; }
            changes.Add((start, c.RemovedLength, Input.Text.Substring(c.Offset, c.AddedLength)));
            delta += c.AddedLength - c.RemovedLength;
        }
        valid = valid && ChangesProduceInput(changes);
        if (!valid && _pendingInputRange is { } pending
            && string.Equals(pending.Text, _block.EditedText, StringComparison.Ordinal))
        {
            // 仅允许使用输入前已记录的真实选区，不进行 diff 或重复字位置推断。
            int added = Input.Text.Length - (pending.Text.Length - pending.Length);
            if (added >= 0 && pending.Start <= Input.Text.Length - added)
            {
                changes = [(pending.Start, pending.Length, Input.Text.Substring(pending.Start, added))];
                valid = ChangesProduceInput(changes);
            }
        }
        if (!valid || !ValidateChanges(changes, out _))
        {
            RestoreInput();
            _rejected("无法安全确定本次输入的字符范围，已保留原文字。请重新选中完整字符后再试。");
            return;
        }
        _beforeEdit();
        foreach (var change in changes.OrderByDescending(c => c.Start))
            _block.ReplaceTextInUtf16Range(change.Start, change.Length, change.Replacement);
        _pendingInputRange = null;
        _edited();
    }

    private bool ChangesProduceInput(IReadOnlyList<(int Start, int Length, string Replacement)> changes)
    {
        var candidate = _block.CloneForDraft();
        foreach (var c in changes.OrderByDescending(c => c.Start))
            if (!candidate.ReplaceTextInUtf16Range(c.Start, c.Length, c.Replacement)) return false;
        return string.Equals(candidate.EditedText, Input.Text, StringComparison.Ordinal);
    }

    private bool ValidateChanges(IReadOnlyList<(int Start, int Length, string Replacement)> changes, out string error)
    {
        error = "请选择完整字符后再修改（不能拆开代理对、组合字或表情）。";
        var candidate = _block.CloneForDraft();
        foreach (var c in changes.OrderByDescending(c => c.Start))
            if (!candidate.ReplaceTextInUtf16Range(c.Start, c.Length, c.Replacement)) return false;
        try
        {
            if (candidate.PreservesScannedPixels && candidate.IsModified)
                candidate.GetPureDeletionPatchRects(_pageWidthPt, _pageHeightPt);
            return true;
        }
        catch (PdfEngineException ex) { error = ex.Message; return false; }
    }

    private void RestoreInput()
    {
        int caret = Math.Clamp(_pendingInputRange?.Start ?? Input.SelectionStart, 0, _block.EditedText.Length);
        _updatingInput = true;
        try { Input.Text = _block.EditedText; }
        finally { _updatingInput = false; }
        _pendingInputRange = null;
        SetSelection(caret, caret);
    }

    private void OnMouseDown(object sender, MouseButtonEventArgs e)
    {
        if (!_block.PreservesScannedPixels) return;
        e.Handled = true;
        Input.Focus();
        var p = e.GetPosition(this);
        SelectAtDisplayPoint(new Point(_originDisplay.X + p.X / _pxScale, _originDisplay.Y + p.Y / _pxScale),
            (Keyboard.Modifiers & ModifierKeys.Shift) != 0);
        if (e.ClickCount >= 3) { SetSelection(0, _block.EditedText.Length); return; }
        if (e.ClickCount == 2)
        {
            int start = _selectionFocus, end = start;
            while (start > 0 && !char.IsWhiteSpace(_block.EditedText[start - 1]))
                start = EditableTextBlock.PreviousTextElementBoundary(_block.EditedText, start);
            while (end < _block.EditedText.Length && !char.IsWhiteSpace(_block.EditedText[end]))
                end = EditableTextBlock.NextTextElementBoundary(_block.EditedText, end);
            SetSelection(start, end);
            return;
        }
        _dragSelecting = true;
        Input.CaptureMouse();
    }

    private void OnMouseMove(object sender, MouseEventArgs e)
    {
        if (!_dragSelecting || e.LeftButton != MouseButtonState.Pressed || !_block.PreservesScannedPixels) return;
        var p = e.GetPosition(this);
        SelectAtDisplayPoint(new Point(_originDisplay.X + p.X / _pxScale, _originDisplay.Y + p.Y / _pxScale), true);
        e.Handled = true;
    }

    private void SetSelection(int anchor, int focus)
    {
        _selectionAnchor = Math.Clamp(anchor, 0, _block.EditedText.Length);
        _selectionFocus = Math.Clamp(focus, 0, _block.EditedText.Length);
        _settingSelection = true;
        try { Input.Select(Math.Min(_selectionAnchor, _selectionFocus), Math.Abs(_selectionFocus - _selectionAnchor)); }
        finally { _settingSelection = false; }
        RestartCaret();
    }

    private void RestartCaret()
    {
        _caretVisible = true;
        _selectionSurface.InvalidateVisual();
    }

    private sealed class SelectionSurface(ScannedInlineTextEditor owner) : FrameworkElement
    {
        protected override void OnRender(DrawingContext dc)
        {
            if (!owner._block.PreservesScannedPixels || owner._pxScale <= 0) return;
            var input = owner.Input;
            double scale = owner._pxScale;
            Point Local(PdfRectPt r) => new((r.X - owner._originDisplay.X) * scale, (r.Y - owner._originDisplay.Y) * scale);
            if (input.SelectionLength > 0)
            {
                var fill = SystemParameters.HighContrast ? SystemColors.HighlightBrush
                    : new SolidColorBrush(Color.FromArgb(input.IsKeyboardFocused ? (byte)75 : (byte)40, 37, 99, 235));
                foreach (var r in owner._block.CharBoundsForRange(input.SelectionStart, input.SelectionLength))
                    dc.DrawRectangle(fill, null, new Rect(Local(r), new Size(Math.Max(1, r.Width * scale), Math.Max(1, r.Height * scale))));
                return;
            }
            if (!input.IsKeyboardFocused || !owner._caretVisible) return;
            var boxes = owner._block.CurrentCharacterBoundsDisplay;
            int index = Math.Clamp(owner._selectionFocus, 0, boxes.Count);
            var b = boxes.Count == 0 ? owner._block.OriginalBoundsDisplay
                : boxes[index == boxes.Count || (owner._caretAfterPrevious && index > 0) ? index - 1 : index];
            var p = Local(b);
            if (boxes.Count > 0 && (index == boxes.Count || (owner._caretAfterPrevious && index > 0))) p.X += b.Width * scale;
            var pen = new Pen(SystemParameters.HighContrast ? SystemColors.WindowTextBrush
                : new SolidColorBrush(Color.FromRgb(37, 99, 235)), 1.3);
            dc.DrawLine(pen, p, new Point(p.X, p.Y + Math.Max(12, b.Height * scale)));
        }
    }
}
