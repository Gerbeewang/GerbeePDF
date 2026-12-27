// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
namespace GerbeePDF.Core;

/// <summary>
/// 按子命令隔离布尔开关与带值选项的 CLI 参数解析器（与 macOS CLIArgumentParser 1:1 对齐）。
/// 彻底避免 --json（ask 开关 vs compare/invoice-pack 输出路径）与 --marks（nup/booklet 开关 vs bleed 组合值）跨命令互毁。
/// </summary>
public static class CliArgumentParser
{
    public sealed record Parsed(
        List<string> Positionals,
        Dictionary<string, string> Flags,
        HashSet<string> Switches);

    public static readonly HashSet<string> CommonBooleanSwitches = new(StringComparer.OrdinalIgnoreCase)
    {
        "remove-bg", "no-dedup", "no-scale", "landscape", "portrait",
        "no-border", "page-numbers", "border", "vertical", "transparent", "grayscale", "help",
        "no-rotate", "silent", "print", "no-keep-orientation", "no-denoise", "ocr", "skip-unused",
        "no-alpha", "list", "original", "fold", "diagnose-only", "allow-permission-bypass", "deskew",
        "libreoffice", "retry", "dry-run", "apply", "undo", "force", "no-ocr", "flip-back", "split",
        "no-trim", "no-summary", "no-label", "from-toc", "from-headings", "lossless", "strict-below",
        "keep-text", "images", "no-page-comments", "overwrite", "no-merge-pages", "sheet-per-table",
        "no-verify", "continue-on-error", "recursive", "bake-forms", "keep-links", "keep-bookmarks",
        "keep-metadata", "keep-vector", "background-only", "flatten", "invert", "stop-on-error"
    };

    private static readonly Dictionary<string, HashSet<string>> PerCommandBooleanSwitches = new(StringComparer.OrdinalIgnoreCase)
    {
        ["ask"] = new(StringComparer.OrdinalIgnoreCase) { "json" },
        ["nup"] = new(StringComparer.OrdinalIgnoreCase) { "marks" },
        ["booklet"] = new(StringComparer.OrdinalIgnoreCase) { "marks" }
    };

    public static HashSet<string> BooleanSwitchesFor(string command)
    {
        var set = new HashSet<string>(CommonBooleanSwitches, StringComparer.OrdinalIgnoreCase);
        if (PerCommandBooleanSwitches.TryGetValue(command, out var extra))
        {
            set.UnionWith(extra);
        }
        return set;
    }

    private static bool IsTruthy(string v) => v.ToLowerInvariant() is "1" or "true" or "yes" or "on";
    private static bool IsFalsy(string v) => v.ToLowerInvariant() is "0" or "false" or "no" or "off";

    private static string? OptionKey(string token)
    {
        if (!token.StartsWith("--", StringComparison.Ordinal) || token.Length <= 2) return null;
        var body = token[2..];
        var eq = body.IndexOf('=');
        return eq >= 0 ? body[..eq] : body;
    }

    public static Parsed Parse(string command, string[] args)
    {
        var boolSwitches = BooleanSwitchesFor(command);
        var pos = new List<string>();
        var flags = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        var switches = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

        for (var i = 0; i < args.Length; i++)
        {
            var a = args[i];
            if (a.StartsWith("--", StringComparison.Ordinal) && a.Length > 2)
            {
                var body = a[2..];
                var eq = body.IndexOf('=');
                var key = eq >= 0 ? body[..eq] : body;
                string? inlineValue = eq >= 0 ? body[(eq + 1)..] : null;

                if (boolSwitches.Contains(key))
                {
                    if (inlineValue is not null)
                    {
                        if (!IsFalsy(inlineValue)) switches.Add(key);
                        continue;
                    }
                    if (i + 1 < args.Length && (IsTruthy(args[i + 1]) || IsFalsy(args[i + 1])))
                    {
                        if (IsTruthy(args[i + 1])) switches.Add(key);
                        i++;
                        continue;
                    }
                    switches.Add(key);
                    continue;
                }

                if (inlineValue is not null)
                {
                    flags[key] = inlineValue;
                    continue;
                }

                if (i + 1 < args.Length)
                {
                    var next = args[i + 1];
                    var nextKey = OptionKey(next);
                    var nextIsBool = nextKey is not null && boolSwitches.Contains(nextKey);
                    if (!nextIsBool)
                    {
                        flags[key] = next;
                        i++;
                        continue;
                    }
                }

                switches.Add(key);
            }
            else
            {
                pos.Add(a);
            }
        }

        return new Parsed(pos, flags, switches);
    }
}
