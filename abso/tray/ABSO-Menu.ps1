# ABSO-Menu.ps1 - Menu renderer, icons/logos, display summary, status hero, and search
# Dot-sourced by ABSO-Tray.ps1.

# ============================================================================
# COLOR HELPERS
# ============================================================================

function Get-CategoryColor {
    param(
        [string]$Category,
        [System.Drawing.Color]$Fallback = $script:Colors.Text
    )
    if ($Category -and $script:CategoryColors.ContainsKey($Category)) {
        return $script:CategoryColors[$Category]
    }
    return $Fallback
}

function Blend-Color {
    param(
        [System.Drawing.Color]$Base,
        [System.Drawing.Color]$Overlay,
        [double]$Ratio = 0.2
    )
    $ratio = [Math]::Max(0.0, [Math]::Min(1.0, $Ratio))
    $r = [int]([Math]::Round($Base.R * (1 - $ratio) + $Overlay.R * $ratio))
    $g = [int]([Math]::Round($Base.G * (1 - $ratio) + $Overlay.G * $ratio))
    $b = [int]([Math]::Round($Base.B * (1 - $ratio) + $Overlay.B * $ratio))
    return [System.Drawing.Color]::FromArgb(255, $r, $g, $b)
}

function Get-TraySectionHeaderTint {
    param([string]$Section)

    switch -Regex ($Section) {
        "^Favorites$" { return (Blend-Color -Base $script:Colors.FavoriteStar -Overlay $script:Colors.Text -Ratio 0.42) }
        "^Recent$" { return (Blend-Color -Base $script:Colors.AccentBlue -Overlay $script:Colors.Text -Ratio 0.36) }
        "^Profiles$" { return (Blend-Color -Base $script:Colors.AccentGold -Overlay $script:Colors.Text -Ratio 0.30) }
        default { return $script:Colors.TextDim }
    }
}

function Get-TrayCategoryHeaderTint {
    param(
        [string]$Category,
        [System.Drawing.Color]$CategoryColor
    )

    $baseColor = if ($CategoryColor) { $CategoryColor } else { Get-CategoryColor -Category $Category -Fallback $script:Colors.TextDim }
    return (Blend-Color -Base $baseColor -Overlay $script:Colors.Text -Ratio 0.28)
}

function Dim-Color {
    param(
        [System.Drawing.Color]$Color,
        [int]$Alpha = 200
    )
    $alpha = [Math]::Max(0, [Math]::Min(255, $Alpha))
    return [System.Drawing.Color]::FromArgb($alpha, $Color.R, $Color.G, $Color.B)
}

# ============================================================================
# CUSTOM DARK THEME RENDERER (ToolStripRenderer)
# ============================================================================

Add-Type -TypeDefinition @"
using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Runtime.InteropServices;
using System.Windows.Forms;

public class DarkThemeRenderer : ToolStripProfessionalRenderer
{
    // Penumbra palette - editorial tech, deep ink with a single lagoon accent.
    private static readonly Color BgColor = Color.FromArgb(255, 7, 24, 29);   // ink-100
    private static readonly Color BgDark = Color.FromArgb(255, 4, 15, 18);     // ink-000
    private static readonly Color BgSubtle = Color.FromArgb(255, 11, 35, 42);  // ink-200
    private static readonly Color SepColor = Color.FromArgb(255, 12, 44, 49);  // rule-soft
    private static readonly Color BorderColor = Color.FromArgb(255, 26, 88, 90); // rule-strong
    private static readonly Color AccentGold = Color.FromArgb(255, 0, 245, 212);  // phosphor cyan (key name kept for diff hygiene)
    private static readonly Color AccentGoldDim = Color.FromArgb(60, 0, 245, 212);
    private static readonly Color TextPaper = Color.FromArgb(255, 225, 244, 240);
    private static readonly Color TextMist = Color.FromArgb(255, 148, 183, 182);
    public static int PulseFrame = 0;

    // The pulse changes only the status lane and checked rows
    // (every PulseFrame use below is behind one of these tests), so a pulse
    // frame repaints just those. Repainting the whole strip redrew every
    // static row about 11 times a second while the menu was open.
    public static bool IsPulsingItem(ToolStripItem item)
    {
        if (item.AccessibleName == "__status_bar__") return true;
        var menuItem = item as ToolStripMenuItem;
        return menuItem != null && menuItem.Checked && !TileMenuStrip.IsTile(item);
    }

    public static void RepaintPulsingItems(ToolStrip strip)
    {
        if (strip == null || strip.IsDisposed || !strip.Visible) return;
        foreach (ToolStripItem item in strip.Items)
        {
            if (item.Available && IsPulsingItem(item))
            {
                // Painted at once, one item at a time: a deferred paint covers
                // the box around everything invalidated, and the banner at the
                // top with the status line at the bottom boxes in every row.
                item.Invalidate();
                strip.Update();
            }
            var parent = item as ToolStripDropDownItem;
            if (parent != null && parent.HasDropDownItems && parent.DropDown.Visible) RepaintPulsingItems(parent.DropDown);
        }
    }
    private const int SafeMenuMaxWidth = 520;

    public DarkThemeRenderer() : base(new DarkColorTable()) { }

    private static int GetSafeItemWidth(ToolStripItem item)
    {
        int width = 0;
        if (item != null)
        {
            width = item.Width;
            if (item.Owner != null)
            {
                int ownerWidth = item.Owner.ClientSize.Width;
                if (ownerWidth <= 0) ownerWidth = item.Owner.Width;
                if (ownerWidth > 0) width = width > 0 ? Math.Min(width, ownerWidth) : ownerWidth;
            }
        }
        if (width <= 0) width = SafeMenuMaxWidth;
        return Math.Max(1, Math.Min(SafeMenuMaxWidth, width));
    }

    private static Rectangle GetSafeItemRect(ToolStripItem item, int insetX, int insetY)
    {
        int width = GetSafeItemWidth(item);
        int height = item != null ? item.Height : 0;
        return new Rectangle(insetX, insetY, Math.Max(1, width - (insetX * 2)), Math.Max(1, height - (insetY * 2)));
    }

    private static Rectangle GetBoundedRowRect(Rectangle rect, int maxWidth, int minWidth)
    {
        int boundedWidth = Math.Min(rect.Width, Math.Max(1, maxWidth));
        boundedWidth = Math.Max(Math.Min(rect.Width, Math.Max(1, minWidth)), boundedWidth);
        return new Rectangle(rect.X, rect.Y, Math.Max(1, boundedWidth), rect.Height);
    }

    private static int GetSafeChipRight(ToolStripItem item)
    {
        return Math.Max(48, GetSafeItemWidth(item) - ChipRightMargin);
    }

    private const int ChipRightMargin = 24;
    private const int ChipGap = 4;
    private const int LabelChipGap = 8;

    private static float FlyoutChipFontSize(string rowName)
    {
        if (rowName == "__flyout_command__") return 7.4f;
        return rowName == "__game_flyout_header__" ? 7.0f : 7.2f;
    }

    // Used both to draw a flyout row's chip and to size the flyout for it.
    private static int FlyoutChipWidth(Graphics g, Font font, string rowName, string chip)
    {
        int text = (int)Math.Ceiling(g.MeasureString(chip, font).Width);
        if (rowName == "__flyout_command__") return Math.Max(42, Math.Min(88, text + 12));
        if (rowName == "__game_flyout_header__") return Math.Max(36, Math.Min(76, text + 12));
        return Math.Max(42, Math.Min(76, text + 14));
    }

    // Gives a flyout and all its rows one width: what its widest row needs to
    // show the whole label and its chips. Left alone, WinForms sizes the popup
    // from the label text only, knows nothing of the chips painted here, and
    // never stretches rows to a wider popup. A game's header may shorten its
    // label, so it asks for headerWidth instead of its full text.
    public static void FitFlyout(ToolStripDropDown flyout, int headerWidth, int maxWidth)
    {
        int width = 0;
        using (Graphics g = Graphics.FromHwnd(IntPtr.Zero))
        {
            g.TextRenderingHint = System.Drawing.Text.TextRenderingHint.ClearTypeGridFit;
            foreach (ToolStripItem item in flyout.Items)
            {
                if (!(item is ToolStripMenuItem) || !item.Available) continue;
                // The stock width covers the icon column and the widest label.
                int needed = item.GetPreferredSize(Size.Empty).Width - item.Padding.Horizontal;
                string name = item.AccessibleName;
                if (name == "__game_flyout_header__")
                {
                    needed = Math.Max(needed, headerWidth - flyout.Padding.Right);
                }
                else
                {
                    int row = flyout.Padding.Left + 4 + (int)Math.Ceiling(g.MeasureString(item.Text, item.Font).Width);
                    using (Font chipFont = ResolveEyebrowFont(FlyoutChipFontSize(name)))
                    {
                        string[] chips = (item.AccessibleDescription ?? "").Split(new char[] { '|' }, StringSplitOptions.RemoveEmptyEntries);
                        foreach (string chip in chips) row += FlyoutChipWidth(g, chipFont, name, chip.Trim()) + ChipGap;
                    }
                    needed = Math.Max(needed, row + LabelChipGap + ChipRightMargin);
                }
                width = Math.Max(width, needed);
            }
        }
        width = Math.Min(width, maxWidth - flyout.Padding.Right);
        foreach (ToolStripItem item in flyout.Items)
        {
            if (!(item is ToolStripMenuItem)) continue;
            int stock = item.GetPreferredSize(Size.Empty).Width - item.Padding.Horizontal;
            item.Padding = new Padding(0, 0, Math.Max(0, width - stock), 0);
        }
        flyout.MinimumSize = new Size(width + flyout.Padding.Right, 0);
        flyout.MaximumSize = new Size(maxWidth, 0);
    }

    // Semantic chip colors: a badge's meaning picks its tint, never the row's
    // accent (a pale game accent used to turn every chip prototype-gray).
    private static Color ChipTint(string chip, Color fallback)
    {
        string token = (chip ?? "").Trim().ToUpperInvariant();
        int lastSpace = token.LastIndexOf(' ');
        if (lastSpace > 0) token = token.Substring(lastSpace + 1);
        switch (token)
        {
            case "G-SYNC": return Color.FromArgb(255, 0, 245, 212);
            case "NO-SYNC": return Color.FromArgb(255, 148, 183, 182);
            case "OFFLINE": return Color.FromArgb(255, 148, 183, 182);
            case "SDR": return Color.FromArgb(255, 148, 183, 182);
            case "CAPTURE": return Color.FromArgb(255, 82, 199, 244);
            case "CAP": return Color.FromArgb(255, 82, 199, 244);
            case "HDR": return Color.FromArgb(255, 245, 184, 64);
            case "ONLINE": return Color.FromArgb(255, 61, 222, 147);
            case "FIX": return Color.FromArgb(255, 245, 184, 64);
            case "RESTART": return Color.FromArgb(255, 245, 184, 64);
            case "MIXED": return Color.FromArgb(255, 245, 184, 64);
            case "CHECK": return Color.FromArgb(255, 82, 199, 244);
            case "PREVIEW": return Color.FromArgb(255, 82, 199, 244);
            default: return fallback;
        }
    }

    // Flat instrument chip: hairline border, faint flat fill, tint-lit mono
    // text. Replaces the gradient pills that read as beveled buttons.
    private static void DrawInstrumentChip(Graphics g, Font font, Rectangle rect, string text, Color tint, int edgeAlpha)
    {
        using (var fill = new SolidBrush(Color.FromArgb(28, tint.R, tint.G, tint.B)))
        {
            FillRoundRect(g, fill, rect, 3);
        }
        using (var pen = new Pen(Color.FromArgb(edgeAlpha, tint.R, tint.G, tint.B), 1f))
        {
            DrawRoundRect(g, pen, rect, 3);
        }
        using (var textBrush = new SolidBrush(Color.FromArgb(242,
            Math.Min(255, tint.R + 60), Math.Min(255, tint.G + 60), Math.Min(255, tint.B + 60))))
        using (var fmt = new StringFormat())
        {
            fmt.Alignment = StringAlignment.Center;
            fmt.LineAlignment = StringAlignment.Center;
            fmt.Trimming = StringTrimming.EllipsisCharacter;
            fmt.FormatFlags = StringFormatFlags.NoWrap;
            g.DrawString(text, font, textBrush, rect, fmt);
        }
    }

    private static Color MixColor(Color baseColor, Color overlay, double ratio)
    {
        ratio = Math.Max(0.0, Math.Min(1.0, ratio));
        int r = (int)Math.Round(baseColor.R * (1.0 - ratio) + overlay.R * ratio);
        int g = (int)Math.Round(baseColor.G * (1.0 - ratio) + overlay.G * ratio);
        int b = (int)Math.Round(baseColor.B * (1.0 - ratio) + overlay.B * ratio);
        return Color.FromArgb(255, Math.Max(0, Math.Min(255, r)), Math.Max(0, Math.Min(255, g)), Math.Max(0, Math.Min(255, b)));
    }

    // Paint the entire menu background with a subtle vertical gradient
    protected override void OnRenderToolStripBackground(ToolStripRenderEventArgs e)
    {
        try
        {
            var g = e.Graphics;
            var bounds = e.AffectedBounds;
            if (bounds.Width < 1 || bounds.Height < 1) { base.OnRenderToolStripBackground(e); return; }
            using (var brush = new LinearGradientBrush(
                bounds, BgSubtle, BgColor, LinearGradientMode.Vertical))
            {
                var blend = new ColorBlend(3);
                blend.Colors = new Color[] { BgSubtle, BgColor, BgDark };
                blend.Positions = new float[] { 0f, 0.15f, 1f };
                brush.InterpolationColors = blend;
                g.FillRectangle(brush, bounds);
            }
        }
        catch { base.OnRenderToolStripBackground(e); }
    }

    // Paint the menu border with accent and subtle inner shadow
    protected override void OnRenderToolStripBorder(ToolStripRenderEventArgs e)
    {
        try
        {
            var g = e.Graphics;
            int w = e.ToolStrip.Width;
            int h = e.ToolStrip.Height;
            if (w < 2 || h < 2) return;

            // Outer border
            using (var pen = new Pen(BorderColor, 1f))
            {
                g.DrawRectangle(pen, 0, 0, w - 1, h - 1);
            }

            // Top accent gradient line (gold, bright center, fading edges)
            using (var brush = new LinearGradientBrush(
                new Point(0, 0), new Point(Math.Max(1, w), 0),
                Color.FromArgb(0, AccentGold.R, AccentGold.G, AccentGold.B),
                Color.FromArgb(0, AccentGold.R, AccentGold.G, AccentGold.B)))
            {
                var blend = new ColorBlend(5);
                blend.Colors = new Color[] {
                    Color.FromArgb(10, AccentGold.R, AccentGold.G, AccentGold.B),
                    Color.FromArgb(160, AccentGold.R, AccentGold.G, AccentGold.B),
                    Color.FromArgb(220, AccentGold.R, AccentGold.G, AccentGold.B),
                    Color.FromArgb(160, AccentGold.R, AccentGold.G, AccentGold.B),
                    Color.FromArgb(10, AccentGold.R, AccentGold.G, AccentGold.B)
                };
                blend.Positions = new float[] { 0f, 0.2f, 0.5f, 0.8f, 1f };
                brush.InterpolationColors = blend;
                using (var pen = new Pen(brush, 2f))
                {
                    g.DrawLine(pen, 1, 0, w - 2, 0);
                }
            }

            // Subtle inner highlight along top (gives depth)
            using (var pen = new Pen(Color.FromArgb(8, 255, 255, 255), 1f))
            {
                g.DrawLine(pen, 1, 1, w - 2, 1);
            }

            // Corner accents: short brackets inside the lower corners, so the
            // frame reads as a built panel and not a bare outline. The upper
            // edge already carries the accent line.
            if (w > 80 && h > 80)
            {
                using (var pen = new Pen(Color.FromArgb(150, AccentGold.R, AccentGold.G, AccentGold.B), 1f))
                {
                    int inset = 4;
                    int arm = 12;
                    g.DrawLine(pen, inset, h - 1 - inset, inset + arm, h - 1 - inset);
                    g.DrawLine(pen, inset, h - 1 - inset, inset, h - 1 - inset - arm);
                    g.DrawLine(pen, w - 1 - inset, h - 1 - inset, w - 1 - inset - arm, h - 1 - inset);
                    g.DrawLine(pen, w - 1 - inset, h - 1 - inset, w - 1 - inset, h - 1 - inset - arm);
                }
            }
        }
        catch {}
    }

    // Paint item backgrounds with richer hover highlighting
    protected override void OnRenderMenuItemBackground(ToolStripItemRenderEventArgs e)
    {
        var g = e.Graphics;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        // Set for every row, not inherited: one Graphics paints all the rows
        // of a full repaint, so chip labels took the text mode the row above
        // left behind and changed face when a row was repainted on its own.
        g.TextRenderingHint = System.Drawing.Text.TextRenderingHint.ClearTypeGridFit;
        int w = GetSafeItemWidth(e.Item);
        int h = e.Item.Height;
        if (w < 2 || h < 2) return; // guard against zero-size layout passes
        var rect = GetSafeItemRect(e.Item, 3, 1);

        try
        {
            if (TileMenuStrip.IsTile(e.Item)) { PaintTile(g, (ToolStripMenuItem)e.Item); return; }

            // --- Hero Banner: active profile status item ---
            // The active profile as a card in the squares' panel style: the
            // game's own logo (or its drawn mark), an eyebrow that says what
            // state the profile is in, the game in bold (bold marks only the
            // active profile) and the variant or the state's detail under it.
            // Nothing on it moves; its color is the state's.
            var tag = e.Item.Tag as string;
            if (tag == "__brand_header__") { PaintBrandHeader(g, e.Item, w, h); return; }
            if (tag == "__hero_banner__")
            {
                PaintHeroCard(g, (ToolStripMenuItem)e.Item, w, h);
                return;
            }

            // --- Status lane: compact truth chips for the durable tray footer ---
            if (e.Item.AccessibleName == "__status_bar__")
            {
                string chipRaw = e.Item.AccessibleDescription ?? "";
                Color tint = e.Item.ForeColor;
                if (chipRaw.Contains("FIX") || chipRaw.Contains("RESTART"))
                {
                    tint = Color.FromArgb(255, 245, 184, 64);
                }
                else if (chipRaw.Contains("CHECK") || chipRaw.Contains("PREVIEW"))
                {
                    tint = Color.FromArgb(255, 82, 199, 244);
                }
                else if (chipRaw.Contains("BACKUP"))
                {
                    tint = Color.FromArgb(255, 196, 137, 255);
                }
                else if (chipRaw.Contains("MIXED"))
                {
                    tint = Color.FromArgb(255, 245, 184, 64);
                }
                else if (chipRaw.Contains("DISPLAY") || chipRaw.Contains("GPU") || chipRaw.Contains("HZ"))
                {
                    tint = Color.FromArgb(255, 82, 199, 244);
                }
                else if (chipRaw.Contains("NO-DATA"))
                {
                    tint = Color.FromArgb(255, 95, 127, 127);
                }

                double statusWave = (Math.Sin(PulseFrame / 5.5) + 1.0) / 2.0;
                int fillAlpha = 14 + (int)(statusWave * 10);
                int edgeAlpha = 28 + (int)(statusWave * 28);
                if (rect.Width > 0 && rect.Height > 0)
                {
                    using (var brush = new LinearGradientBrush(
                        rect,
                        Color.FromArgb(fillAlpha, tint.R, tint.G, tint.B),
                        Color.FromArgb(5, tint.R, tint.G, tint.B),
                        LinearGradientMode.Horizontal))
                    {
                        FillRoundRect(g, brush, rect, 4);
                    }
                    using (var pen = new Pen(Color.FromArgb(edgeAlpha, tint.R, tint.G, tint.B), 1f))
                    {
                        DrawRoundRect(g, pen, rect, 4);
                    }

                    int railX = rect.X + 5;
                    int railH = Math.Max(4, rect.Height - 9);
                    using (var railBrush = new LinearGradientBrush(
                        new Rectangle(railX, rect.Y + 4, 3, railH),
                        Color.FromArgb(45, tint.R, tint.G, tint.B),
                        Color.FromArgb(170, tint.R, tint.G, tint.B),
                        LinearGradientMode.Vertical))
                    {
                        FillRoundRect(g, railBrush, new Rectangle(railX, rect.Y + 4, 3, railH), 1);
                    }

                    int sweepWidth = Math.Max(34, Math.Min(76, rect.Width / 3));
                    int sweepTravel = Math.Max(1, rect.Width - sweepWidth - 20);
                    int sweepX = rect.X + 12 + ((PulseFrame * 5) % sweepTravel);
                    using (var sweepPen = new Pen(Color.FromArgb(32 + (int)(statusWave * 36), tint.R, tint.G, tint.B), 1.0f))
                    {
                        sweepPen.StartCap = LineCap.Round;
                        sweepPen.EndCap = LineCap.Round;
                        g.DrawLine(sweepPen, sweepX, rect.Y + 2, Math.Min(rect.Right - 9, sweepX + sweepWidth), rect.Y + 2);
                    }
                }
                return;
            }

            // --- Top-level flyout commands and game group rows ---
            // No always-on decoration: idle rows are bare surface (uniform
            // emphasis — identity lives in medallions/chips, feedback in the
            // hover/selected states). The old animated pills and per-row
            // lanes marked SOME rows and not others, reading as asymmetry.

            // --- Section headers: disabled + bold items (section/category) ---
            // Headers carry NO band/rail/underline decoration: the text pass
            // draws a flush-left label with one trailing hairline rule. Paint
            // the item's own BackColor so no default disabled surface leaks.
            if (!e.Item.Enabled && e.Item.Font != null && e.Item.Font.Bold)
            {
                using (var backBrush = new SolidBrush(e.Item.BackColor))
                {
                    g.FillRectangle(backBrush, 0, 0, w, h);
                }
                return;
            }

            PaintGroupPanel(g, e.Item, w, h);

            var profileMenuItem = e.Item as ToolStripMenuItem;
            bool isActiveProfileRow = e.Item.AccessibleName == "__profile_menu_item__" &&
                profileMenuItem != null && profileMenuItem.Checked;
            if (isActiveProfileRow)
            {
                Color tint = e.Item.ForeColor;
                double wave = (Math.Sin(PulseFrame / 4.0) + 1.0) / 2.0;
                int fillAlpha = 24 + (int)(wave * 18);
                int ringAlpha = 52 + (int)(wave * 58);
                Rectangle activeRect = GetBoundedRowRect(rect, 430, 250);

                if (activeRect.Width > 0 && activeRect.Height > 0)
                {
                    using (var brush = new LinearGradientBrush(
                        activeRect,
                        Color.FromArgb(fillAlpha, tint.R, tint.G, tint.B),
                        Color.FromArgb(10, tint.R, tint.G, tint.B),
                        LinearGradientMode.Horizontal))
                    {
                        FillRoundRect(g, brush, activeRect, 5);
                    }
                    using (var pen = new Pen(Color.FromArgb(ringAlpha, tint.R, tint.G, tint.B), 1f))
                    {
                        DrawRoundRect(g, pen, activeRect, 5);
                    }

                    int sweepWidth = Math.Max(36, Math.Min(84, activeRect.Width / 3));
                    int sweepTravel = Math.Max(1, activeRect.Width - sweepWidth - 18);
                    int sweepX = activeRect.X + 9 + ((PulseFrame * 7) % sweepTravel);
                    using (var sweepPen = new Pen(Color.FromArgb(80 + (int)(wave * 85), tint.R, tint.G, tint.B), 1.25f))
                    {
                        g.DrawLine(sweepPen, sweepX, activeRect.Y + 2, Math.Min(activeRect.Right - 9, sweepX + sweepWidth), activeRect.Y + 2);
                    }
                }

                using (var brush = new SolidBrush(Color.FromArgb(30 + (int)(wave * 25), tint.R, tint.G, tint.B)))
                {
                    g.FillEllipse(brush, 2, rect.Y - 2, 28, rect.Height + 4);
                }
            }

            if (e.Item.Selected && e.Item.Enabled)
            {
                Color tint = e.Item.ForeColor;
                Rectangle selectedRect = GetBoundedRowRect(rect, 440, 250);

                if (selectedRect.Width > 0 && selectedRect.Height > 0)
                {
                    // Gradient fill: category-tinted with subtle horizontal gradient
                    using (var brush = new LinearGradientBrush(
                        selectedRect, Color.FromArgb(35, tint.R, tint.G, tint.B),
                        Color.FromArgb(12, tint.R, tint.G, tint.B),
                        LinearGradientMode.Horizontal))
                    {
                        FillRoundRect(g, brush, selectedRect, 5);
                    }

                    // Subtle border
                    using (var pen = new Pen(Color.FromArgb(40, tint.R, tint.G, tint.B), 1f))
                    {
                        DrawRoundRect(g, pen, selectedRect, 5);
                    }
                }

                // Left accent bar with vertical gradient (full alpha center, fading top/bottom)
                var barRect = new Rectangle(3, rect.Y + 2, 3, rect.Height - 4);
                if (barRect.Width > 0 && barRect.Height > 2)
                {
                    using (var brush = new LinearGradientBrush(
                        barRect,
                        Color.FromArgb(60, tint.R, tint.G, tint.B),
                        Color.FromArgb(60, tint.R, tint.G, tint.B),
                        LinearGradientMode.Vertical))
                    {
                        var blend = new ColorBlend(3);
                        blend.Colors = new Color[] {
                            Color.FromArgb(60, tint.R, tint.G, tint.B),
                            Color.FromArgb(220, tint.R, tint.G, tint.B),
                            Color.FromArgb(60, tint.R, tint.G, tint.B)
                        };
                        blend.Positions = new float[] { 0f, 0.5f, 1f };
                        brush.InterpolationColors = blend;
                        FillRoundRect(g, brush, barRect, 1);
                    }
                }

                // Soft circle glow behind the image area (icon glow)
                using (var brush = new SolidBrush(Color.FromArgb(20, tint.R, tint.G, tint.B)))
                {
                    g.FillEllipse(brush, 2, rect.Y - 2, 28, rect.Height + 4);
                }

                // Subtle glow on the left edge
                using (var brush = new SolidBrush(Color.FromArgb(15, tint.R, tint.G, tint.B)))
                {
                    g.FillRectangle(brush, 3, rect.Y, 30, rect.Height);
                }

                // Right-edge gradient fade for card depth
                int fadeW = 30;
                var fadeRect = new Rectangle(selectedRect.Right - fadeW, selectedRect.Y, fadeW, selectedRect.Height);
                if (fadeRect.Width > 0 && fadeRect.Height > 0)
                {
                    using (var brush = new LinearGradientBrush(
                        fadeRect,
                        Color.FromArgb(0, tint.R, tint.G, tint.B),
                        Color.FromArgb(8, tint.R, tint.G, tint.B),
                        LinearGradientMode.Horizontal))
                    {
                        g.FillRectangle(brush, fadeRect);
                    }
                }
            }
            else if (e.Item.Pressed)
            {
                if (rect.Width > 0 && rect.Height > 0)
                {
                    using (var brush = new SolidBrush(Color.FromArgb(25, 255, 255, 255)))
                    {
                        FillRoundRect(g, brush, rect, 5);
                    }
                }
            }
        }
        catch
        {
            // Silently swallow GDI+ rendering errors to prevent .NET popups
        }
    }

    // --- Group panels -------------------------------------------------------
    // Every run of consecutive rows (a section's profiles, a game's variants,
    // the command rows) sits on one raised panel with a hairline edge. The
    // treatment is identical for every row, so it adds structure and depth
    // without giving any single row more emphasis than another.
    private static readonly Color PanelFill = Color.FromArgb(255, 9, 31, 37);
    private static readonly Color PanelEdge = Color.FromArgb(255, 18, 60, 66);
    private static readonly Color PanelLift = Color.FromArgb(255, 24, 78, 84);

    private static bool IsPanelRow(ToolStripItem item)
    {
        // Available, not Visible: Visible also reports the parent's state,
        // and a row hidden by the search filter clears Available.
        if (item == null || !item.Available || !item.Enabled) return false;
        if (!(item is ToolStripMenuItem)) return false;
        if ((item.Tag as string) == "__hero_banner__") return false;
        if (item.AccessibleName == "__status_bar__") return false;
        return true;
    }

    private static ToolStripItem AvailableNeighbour(ToolStrip owner, int index, int step)
    {
        for (int i = index + step; i >= 0 && i < owner.Items.Count; i += step)
        {
            if (owner.Items[i].Available) return owner.Items[i];
        }
        return null;
    }

    private static void PaintGroupPanel(Graphics g, ToolStripItem item, int w, int h)
    {
        ToolStrip owner = item.Owner;
        if (owner == null || !IsPanelRow(item) || w < 40) return;
        int index = owner.Items.IndexOf(item);
        bool first = !IsPanelRow(AvailableNeighbour(owner, index, -1));
        bool last = !IsPanelRow(AvailableNeighbour(owner, index, 1));

        int left = 2;
        int right = w - 3;
        int top = first ? 1 : 0;
        int bottom = h - (last ? 2 : 0);
        using (var fill = new SolidBrush(PanelFill))
        {
            g.FillRectangle(fill, left, top, right - left + 1, bottom - top);
        }
        var smoothing = g.SmoothingMode;
        g.SmoothingMode = SmoothingMode.None;
        using (var edge = new Pen(PanelEdge, 1f))
        {
            g.DrawLine(edge, left, top, left, bottom - 1);
            g.DrawLine(edge, right, top, right, bottom - 1);
            if (last) g.DrawLine(edge, left, bottom - 1, right, bottom - 1);
        }
        if (first)
        {
            using (var lift = new Pen(PanelLift, 1f))
            {
                g.DrawLine(lift, left, top, right, top);
            }
        }
        g.SmoothingMode = smoothing;
    }

    // Custom dark separators with elegant gradient fade
    protected override void OnRenderSeparator(ToolStripSeparatorRenderEventArgs e)
    {
        try
        {
            int y = e.Item.Height / 2;
            var g = e.Graphics;
            int w = GetSafeItemWidth(e.Item);
            if (w <= 42) { base.OnRenderSeparator(e); return; }

            using (var brush = new LinearGradientBrush(
                new Point(20, y), new Point(w - 20, y),
                Color.Transparent, Color.Transparent))
            {
                var blend = new ColorBlend(5);
                blend.Colors = new Color[] {
                    Color.FromArgb(0, SepColor.R, SepColor.G, SepColor.B),
                    Color.FromArgb(60, SepColor.R, SepColor.G, SepColor.B),
                    Color.FromArgb(80, SepColor.R, SepColor.G, SepColor.B),
                    Color.FromArgb(60, SepColor.R, SepColor.G, SepColor.B),
                    Color.FromArgb(0, SepColor.R, SepColor.G, SepColor.B)
                };
                blend.Positions = new float[] { 0f, 0.2f, 0.5f, 0.8f, 1f };
                brush.InterpolationColors = blend;
                using (var pen = new Pen(brush, 1f))
                {
                    g.DrawLine(pen, 20, y, w - 20, y);
                }
            }
        }
        catch { base.OnRenderSeparator(e); }
    }

    // Custom checked item: glowing dot with ring
    protected override void OnRenderItemCheck(ToolStripItemImageRenderEventArgs e)
    {
        if (TileMenuStrip.IsTile(e.Item)) return;
        try
        {
            var g = e.Graphics;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            var r = e.ImageRectangle;
            Color dotColor = e.Item.ForeColor;

            // Outer glow ring
            using (var brush = new SolidBrush(Color.FromArgb(30, dotColor.R, dotColor.G, dotColor.B)))
            {
                g.FillEllipse(brush, r.X, r.Y, 12, 12);
            }
            // Inner solid dot
            using (var brush = new SolidBrush(dotColor))
            {
                g.FillEllipse(brush, r.X + 2, r.Y + 2, 8, 8);
            }
            // Specular highlight
            using (var brush = new SolidBrush(Color.FromArgb(60, 255, 255, 255)))
            {
                g.FillEllipse(brush, r.X + 3, r.Y + 3, 4, 3);
            }
        }
        catch {}
    }

    // Marks are drawn at twice their grid size and scaled into the image
    // rectangle here with a high-quality filter. In the root menu, whose rows
    // are 24 pixels tall, a mark is drawn 20 pixels across, centred on its
    // 16-pixel layout slot; layout metrics are untouched, so the menu and its
    // flyouts keep their sizes. Disabled items (headers and status rows) keep
    // their colours: they are disabled only so they cannot be clicked, and
    // the framework's grey "disabled" rendering erased the game identity from
    // flyout headers.
    public const int RootMenuMarkSize = 20;

    // Detail on hover. While a profile row is hovered, in the root menu or in
    // a flyout, the footer strip of the root menu shows that profile's
    // summary. The strip has a fixed size and only repaints; no item text or
    // size changes, so the menu never re-lays out under the pointer.
    public static string HoverDetail = "";
    public static ToolStripItem HoverDetailHost = null;

    // Background-load cue in the same footer strip, also paint-only. While
    // load is notable the strip shows an amber chip ("CPU 90%") and the cue's
    // detail ("python.exe x20 using 22 of 32 CPUs") only in space the strip leaves
    // free: the chip only when the strip's whole text still fits beside it,
    // the detail only when it fits after that text. The strip's own text and
    // chips are never moved, cut or replaced, so a full strip shows no cue.
    public static string LoadCueChip = "";
    public static string LoadCue = "";
    public static ToolStripItem LoadCueHost = null;

    // Flat tag chip for the tray's own windows (Background Load panel), drawn
    // exactly like the menu's instrument chips.
    public static void DrawTagChip(Graphics g, Font font, Rectangle rect, string text, Color tint)
    {
        DrawInstrumentChip(g, font, rect, text, tint, 120);
    }

    protected override void OnRenderItemImage(ToolStripItemImageRenderEventArgs e)
    {
        if (e.Image == null || TileMenuStrip.IsTile(e.Item)) return;
        if ((e.Item.Tag as string) == "__hero_banner__" || (e.Item.Tag as string) == "__brand_header__") return; // painted with the header
        if (object.ReferenceEquals(e.Item, HoverDetailHost) && !string.IsNullOrEmpty(HoverDetail)) return; // the strip's mark belongs to the active profile
        try
        {
            Graphics g = e.Graphics;
            Rectangle target = e.ImageRectangle;
            if (e.Item.Owner is ContextMenuStrip && e.Item.Height >= RootMenuMarkSize + 2)
            {
                int grow = (RootMenuMarkSize - target.Width) / 2;
                if (grow > 0) target.Inflate(grow, grow);
            }
            var interpolation = g.InterpolationMode;
            var offset = g.PixelOffsetMode;
            g.InterpolationMode = InterpolationMode.HighQualityBicubic;
            g.PixelOffsetMode = PixelOffsetMode.HighQuality;
            g.DrawImage(e.Image, target);
            g.InterpolationMode = interpolation;
            g.PixelOffsetMode = offset;
        }
        catch { base.OnRenderItemImage(e); }
    }

    // A square carries its own "opens a list" mark in its corner; the row
    // arrow would sit in the middle of it.
    protected override void OnRenderArrow(ToolStripArrowRenderEventArgs e)
    {
        if (TileMenuStrip.IsTile(e.Item)) return;
        // In the margin right of the chip: the stock place ignores the chip and
        // put the arrow on top of it.
        e.ArrowRectangle = new Rectangle(GetSafeItemWidth(e.Item) - ChipRightMargin + 4, 0, ChipRightMargin - 8, e.Item.Height);
        e.ArrowColor = TextMist;
        base.OnRenderArrow(e);
    }

    // --- Squares (root menu) ------------------------------------------------
    // What a square shows: the game's logo, its name, and for a single
    // profile the variant under it. Every square gets the same panel; only
    // the active one carries the accent edge and dot, and only a square that
    // opens a list of choices carries the corner mark.
    public sealed class TileFace
    {
        public string Title;
        public string Detail;
        public string GameKey;
        public Image Art;
    }

    private static readonly System.Runtime.CompilerServices.ConditionalWeakTable<ToolStripItem, TileFace> TileFaces =
        new System.Runtime.CompilerServices.ConditionalWeakTable<ToolStripItem, TileFace>();
    private static readonly string[] TileStateChips = new[] { "FIX", "RESTART", "CHECK", "MANUAL" };
    private static Font tileTitleFont;
    private static Font tileDetailFont;
    private static Font tileChipFont;

    public static void SetTileFace(ToolStripItem item, string title, string detail, string gameKey, Image art)
    {
        TileFaces.Remove(item);
        TileFaces.Add(item, new TileFace { Title = title, Detail = detail, GameKey = gameKey, Art = art });
    }

    // A logo that arrives after the menu is built (read from the game's own
    // files in the background) goes onto every square of that game.
    public static void SetGameArt(ToolStrip strip, string gameKey, Image art)
    {
        foreach (ToolStripItem item in strip.Items)
        {
            TileFace face;
            if (TileFaces.TryGetValue(item, out face) && face.GameKey == gameKey)
            {
                face.Art = art;
                item.Invalidate();
            }
        }
    }

    private static bool IsActiveTile(ToolStripMenuItem item)
    {
        if (item.Checked) return true;
        if (item.AccessibleName != "__game_group_row__") return false;
        foreach (ToolStripItem choice in item.DropDownItems)
        {
            var choiceItem = choice as ToolStripMenuItem;
            if (choiceItem != null && choiceItem.Checked) return true;
        }
        return false;
    }

    // Lines broken between words, at most maxLines of them. What does not
    // fit stays on the last line, which ends in an ellipsis when it is drawn.
    // A single word wider than the square breaks after its hyphen.
    private static System.Collections.Generic.List<string> WrapTileText(Graphics g, string text, Font font, int width, int maxLines)
    {
        var lines = new System.Collections.Generic.List<string>();
        if (maxLines < 1) return lines;
        string line = "";
        foreach (string word in text.Split(new char[] { ' ' }, StringSplitOptions.RemoveEmptyEntries))
        {
            string longer = line.Length == 0 ? word : line + " " + word;
            if (lines.Count == maxLines - 1 || g.MeasureString(longer, font).Width <= width) { line = longer; continue; }
            if (line.Length > 0) lines.Add(line);
            int hyphen = word.IndexOf('-');
            if (lines.Count < maxLines - 1 && hyphen > 0 && hyphen < word.Length - 1 && g.MeasureString(word, font).Width > width)
            {
                lines.Add(word.Substring(0, hyphen + 1));
                line = word.Substring(hyphen + 1);
            }
            else line = word;
        }
        if (line.Length > 0) lines.Add(line);
        return lines;
    }

    // --- Menu header ------------------------------------------------------
    // The brand line (mark, name, version, and this PC's GPU and displays
    // on the right) and under it the active profile's card.
    private static Font heroEyebrowFont;
    private static Font heroTitleFont;
    private static Font heroDetailFont;
    private static Font brandNameFont;
    private static Font brandMonoFont;

    private static void EnsureHeaderFonts()
    {
        if (heroTitleFont != null) return;
        heroEyebrowFont = ResolveEyebrowFont(7.2f);
        heroTitleFont = ResolveHeroFont(12.6f, FontStyle.Bold);
        heroDetailFont = ResolveHeroFont(9.2f, FontStyle.Regular);
        brandNameFont = ResolveHeroFont(10.8f, FontStyle.Bold);
        brandMonoFont = ResolveEyebrowFont(7.6f);
    }

    private static void DrawHeaderText(Graphics g, string text, Font font, Color color, Rectangle box, StringAlignment alignment)
    {
        if (string.IsNullOrEmpty(text) || box.Width < 8) return;
        using (var brush = new SolidBrush(color))
        using (var format = new StringFormat())
        {
            format.Alignment = alignment;
            format.LineAlignment = StringAlignment.Center;
            format.Trimming = StringTrimming.EllipsisCharacter;
            format.FormatFlags = StringFormatFlags.NoWrap;
            g.DrawString(text, font, brush, box, format);
        }
    }

    private static void PaintBrandHeader(Graphics g, ToolStripItem item, int w, int h)
    {
        EnsureHeaderFonts();
        g.TextRenderingHint = System.Drawing.Text.TextRenderingHint.ClearTypeGridFit;
        using (var back = new SolidBrush(item.BackColor))
        {
            g.FillRectangle(back, 0, 0, w, h);
        }
        int x = TileMenuStrip.EdgePadding + 2;
        if (item.Image != null)
        {
            int mark = 16;
            g.DrawImage(item.Image, new Rectangle(x, (h - mark) / 2, mark, mark));
            x += mark + 8;
        }
        string[] parts = (item.Text ?? "").Split('|');
        string name = parts[0].Trim();
        string version = parts.Length > 1 ? parts[1].Trim() : "";
        string machine = (item.AccessibleDescription ?? "").Trim();
        int nameWidth = (int)Math.Ceiling(g.MeasureString(name, brandNameFont).Width);
        DrawHeaderText(g, name, brandNameFont, TextPaper, new Rectangle(x, 0, nameWidth + 4, h), StringAlignment.Near);
        x += nameWidth + 4;
        int versionWidth = (int)Math.Ceiling(g.MeasureString(version, brandMonoFont).Width);
        DrawHeaderText(g, version, brandMonoFont, TextMist, new Rectangle(x, 1, versionWidth + 4, h), StringAlignment.Near);
        x += versionWidth + 16;
        DrawHeaderText(g, machine, brandMonoFont, TextMist, new Rectangle(x, 1, w - TileMenuStrip.EdgePadding - 2 - x, h), StringAlignment.Far);
        using (var rule = new Pen(PanelEdge, 1f))
        {
            g.DrawLine(rule, TileMenuStrip.EdgePadding + 1, h - 1, w - TileMenuStrip.EdgePadding - 2, h - 1);
        }
    }

    private static void PaintHeroCard(Graphics g, ToolStripMenuItem item, int w, int h)
    {
        EnsureHeaderFonts();
        g.TextRenderingHint = System.Drawing.Text.TextRenderingHint.ClearTypeGridFit;
        Color tint = Color.FromArgb(255, item.ForeColor);
        using (var back = new SolidBrush(item.BackColor))
        {
            g.FillRectangle(back, 0, 0, w, h);
        }
        // Edges line up with the squares below.
        int inset = TileMenuStrip.EdgePadding + 1;
        var card = new Rectangle(inset, 6, w - 2 * inset - 1, h - 11);
        using (var fill = new SolidBrush(MixColor(PanelFill, tint, 0.07)))
        {
            FillRoundRect(g, fill, card, 6);
        }
        using (var edge = new Pen(tint, 1.6f))
        {
            DrawRoundRect(g, edge, card, 6);
        }

        TileFace face;
        TileFaces.TryGetValue(item, out face);
        Image art = face != null && face.Art != null ? face.Art : item.Image;
        int textX = card.X + 14;
        if (art != null)
        {
            int artSize = Math.Min(40, card.Height - 12);
            var artRect = new Rectangle(card.X + 12, card.Y + (card.Height - artSize) / 2, artSize, artSize);
            var interpolation = g.InterpolationMode;
            var offset = g.PixelOffsetMode;
            g.InterpolationMode = InterpolationMode.HighQualityBicubic;
            g.PixelOffsetMode = PixelOffsetMode.HighQuality;
            g.DrawImage(art, artRect);
            g.InterpolationMode = interpolation;
            g.PixelOffsetMode = offset;
            textX = artRect.Right + 12;
        }

        // Text is "<profile name>|<state detail>"; the name splits into the
        // game and the variant at its first " - ".
        string[] parts = (item.Text ?? "").Split('|');
        string name = parts[0].Trim();
        string stateDetail = parts.Length > 1 ? parts[1].Trim() : "";
        string variant = "";
        int dash = name.IndexOf(" - ", StringComparison.Ordinal);
        if (dash > 0)
        {
            variant = name.Substring(dash + 3).Trim();
            name = name.Substring(0, dash).Trim();
        }
        string eyebrow = (item.AccessibleDescription ?? "").Trim();
        bool settled = eyebrow == "ACTIVE PROFILE";
        string detail = settled && variant.Length > 0 ? variant : stateDetail;
        if (detail.Length == 0) detail = variant;

        int textWidth = card.Right - 30 - textX;
        DrawHeaderText(g, eyebrow, heroEyebrowFont, settled ? MixColor(TextMist, tint, 0.45) : tint,
            new Rectangle(textX, card.Y + 5, textWidth, 13), StringAlignment.Near);
        DrawHeaderText(g, name, heroTitleFont, TextPaper,
            new Rectangle(textX, card.Y + 17, textWidth, 22), StringAlignment.Near);
        DrawHeaderText(g, detail, heroDetailFont, TextMist,
            new Rectangle(textX, card.Y + 38, textWidth, 16), StringAlignment.Near);

        using (var halo = new SolidBrush(Color.FromArgb(60, tint)))
        using (var dot = new SolidBrush(tint))
        {
            g.FillEllipse(halo, card.Right - 19, card.Y + 7, 11, 11);
            g.FillEllipse(dot, card.Right - 17, card.Y + 9, 7, 7);
        }
    }

    private static void PaintTile(Graphics g, ToolStripMenuItem item)
    {
        if (tileTitleFont == null)
        {
            tileTitleFont = ResolveHeroFont(9.0f, FontStyle.Regular);
            tileDetailFont = ResolveHeroFont(7.6f, FontStyle.Regular);
            tileChipFont = ResolveEyebrowFont(6.8f);
        }
        int w = item.Width;
        int h = item.Height;
        TileFace face;
        TileFaces.TryGetValue(item, out face);
        bool command = item.AccessibleName == "__flyout_command__" || item.AccessibleName == "__menu_command__";
        bool active = IsActiveTile(item);
        bool hot = item.Enabled && (item.Selected || item.Pressed);
        Color accent = Color.FromArgb(255, item.ForeColor);
        int ink = item.Enabled ? 255 : 110;

        var box = new Rectangle(1, 1, w - 3, h - 3);
        using (var fill = new SolidBrush(hot ? MixColor(PanelFill, accent, 0.16) : PanelFill))
        {
            FillRoundRect(g, fill, box, 6);
        }
        Color edge = active ? accent : (hot ? MixColor(PanelLift, accent, 0.5) : PanelEdge);
        using (var pen = new Pen(edge, active ? 1.6f : 1f))
        {
            DrawRoundRect(g, pen, box, 6);
        }

        Image art = face != null && face.Art != null ? face.Art : item.Image;
        int artSize = (int)Math.Round(h * (command ? 0.28 : 0.42));
        int artTop = (int)Math.Round(h * (command ? 0.17 : 0.07));
        if (art != null)
        {
            var interpolation = g.InterpolationMode;
            var offset = g.PixelOffsetMode;
            g.InterpolationMode = InterpolationMode.HighQualityBicubic;
            g.PixelOffsetMode = PixelOffsetMode.HighQuality;
            g.DrawImage(art, new Rectangle((w - artSize) / 2, artTop, artSize, artSize));
            g.InterpolationMode = interpolation;
            g.PixelOffsetMode = offset;
        }

        string title = face != null && !string.IsNullOrEmpty(face.Title) ? face.Title : (item.Text ?? "");
        string detail = face != null ? (face.Detail ?? "") : "";
        string chip = null;
        bool stateChip = false;
        if (!command)
        {
            foreach (string part in (item.AccessibleDescription ?? "").Split(new char[] { '|' }, StringSplitOptions.RemoveEmptyEntries))
            {
                if (part == "RECENT") continue;
                if (Array.IndexOf(TileStateChips, part) >= 0) { chip = part; stateChip = true; }
                else if (chip == null) chip = part;
            }
        }

        const int chipHeight = 12;
        int textLeft = 4;
        int textWidth = w - 8;
        int titleStep = tileTitleFont.Height - 2;
        int detailStep = tileDetailFont.Height - 1;
        int y = artTop + artSize + (command ? 5 : 2);
        int limit = h - 4;
        using (var format = new StringFormat())
        {
            format.Alignment = StringAlignment.Center;
            format.LineAlignment = StringAlignment.Near;
            format.Trimming = StringTrimming.EllipsisCharacter;
            format.FormatFlags = StringFormatFlags.NoWrap;
            Color titleColor = command && !hot ? TextMist : TextPaper;
            using (var titleBrush = new SolidBrush(Color.FromArgb(ink, titleColor)))
            {
                // With a variant under it the name keeps to one line: the
                // logo already says which game, the variant says which profile.
                int titleLines = Math.Min(detail.Length > 0 ? 1 : 3, (limit - y) / titleStep);
                foreach (string line in WrapTileText(g, title, tileTitleFont, textWidth, titleLines))
                {
                    g.DrawString(line, tileTitleFont, titleBrush, new RectangleF(textLeft, y, textWidth, tileTitleFont.Height), format);
                    y += titleStep;
                }
            }
            // A state chip (fix, restart) takes the variant's second line.
            int detailLines = Math.Min(stateChip ? 1 : 2, (limit - (stateChip ? chipHeight + 2 : 0) - y) / detailStep);
            bool showsDetail = detail.Length > 0 && detailLines > 0;
            if (showsDetail)
            {
                using (var detailBrush = new SolidBrush(Color.FromArgb(ink, TextMist)))
                {
                    foreach (string line in WrapTileText(g, detail, tileDetailFont, textWidth, detailLines))
                    {
                        g.DrawString(line, tileDetailFont, detailBrush, new RectangleF(textLeft, y, textWidth, tileDetailFont.Height), format);
                        y += detailStep;
                    }
                }
            }
            if (chip != null && (stateChip || !showsDetail) && y + chipHeight <= limit)
            {
                int chipWidth = Math.Min(textWidth, (int)Math.Ceiling(g.MeasureString(chip, tileChipFont).Width) + 6);
                DrawInstrumentChip(g, tileChipFont, new Rectangle((w - chipWidth) / 2, limit - chipHeight, chipWidth, chipHeight), chip, ChipTint(chip, accent), 120);
            }
        }

        if (active)
        {
            using (var halo = new SolidBrush(Color.FromArgb(60, accent)))
            using (var dot = new SolidBrush(accent))
            {
                g.FillEllipse(halo, w - 17, 6, 11, 11);
                g.FillEllipse(dot, w - 15, 8, 7, 7);
            }
        }
        if (item.HasDropDownItems)
        {
            using (var mark = new SolidBrush(Color.FromArgb(hot ? 230 : 150, TextMist)))
            {
                g.FillPolygon(mark, new Point[] { new Point(w - 13, h - 7), new Point(w - 7, h - 7), new Point(w - 7, h - 13) });
            }
        }
    }

    // Dark image margin (skip default rendering)
    protected override void OnRenderImageMargin(ToolStripRenderEventArgs e)
    {
        // Intentionally empty - keeps the entire background dark
    }

    // Override text rendering for cleaner anti-aliasing
    protected override void OnRenderItemText(ToolStripItemTextRenderEventArgs e)
    {
        // Skip default text rendering for hero banner items (text is painted in background pass)
        var tag = e.Item.Tag as string;
        if (tag == "__hero_banner__" || tag == "__brand_header__" || TileMenuStrip.IsTile(e.Item)) return;

        if (e.Item.AccessibleName == "__status_bar__")
        {
            try
            {
                Rectangle textRect = e.TextRectangle;
                string label = (e.Item.Text ?? "").Trim();
                string chipRaw = e.Item.AccessibleDescription ?? "";
                bool showsHoverDetail = object.ReferenceEquals(e.Item, HoverDetailHost) && !string.IsNullOrEmpty(HoverDetail);
                if (showsHoverDetail)
                {
                    label = HoverDetail;
                    chipRaw = "PREVIEW";
                }
                string[] chips = chipRaw.Split(new char[] { '|' }, StringSplitOptions.RemoveEmptyEntries);
                int chipRight = GetSafeChipRight(e.Item);

                using (var chipFont = ResolveEyebrowFont(7.0f))
                using (var chipTextBrush = new SolidBrush(Color.FromArgb(226, 228, 246, 242)))
                using (var chipFormat = new StringFormat())
                {
                    chipFormat.Alignment = StringAlignment.Center;
                    chipFormat.LineAlignment = StringAlignment.Center;
                    chipFormat.Trimming = StringTrimming.EllipsisCharacter;
                    chipFormat.FormatFlags = StringFormatFlags.NoWrap;

                    for (int i = chips.Length - 1; i >= 0; i--)
                    {
                        string chip = chips[i].Trim();
                        if (string.IsNullOrWhiteSpace(chip)) continue;
                        SizeF chipSize = e.Graphics.MeasureString(chip, chipFont);
                        int chipWidth = Math.Max(34, Math.Min(66, (int)Math.Ceiling(chipSize.Width) + 12));
                        int chipX = chipRight - chipWidth;
                        if (chipX <= textRect.X + 82) continue;

                        Rectangle chipRect = new Rectangle(chipX, Math.Max(3, (e.Item.Height - 15) / 2), chipWidth, 15);
                        Color tint = e.Item.ForeColor;
                        if (chip == "FIX" || chip == "RESTART")
                        {
                            tint = Color.FromArgb(255, 245, 184, 64);
                        }
                        else if (chip == "CHECK" || chip == "PREVIEW")
                        {
                            tint = Color.FromArgb(255, 82, 199, 244);
                        }
                        else if (chip == "BACKUP")
                        {
                            tint = Color.FromArgb(255, 196, 137, 255);
                        }
                        else if (chip == "MIXED")
                        {
                            tint = Color.FromArgb(255, 245, 184, 64);
                        }
                        else if (chip == "DISPLAY" || chip == "GPU" || chip == "HZ")
                        {
                            tint = Color.FromArgb(255, 82, 199, 244);
                        }
                        else if (chip == "NO-DATA")
                        {
                            tint = Color.FromArgb(255, 95, 127, 127);
                        }

                        tint = ChipTint(chip, tint);
                        DrawInstrumentChip(e.Graphics, chipFont, chipRect, chip, tint, 120);
                        chipRight = chipX - 4;
                    }

                    bool showsLoadCue = !showsHoverDetail
                        && object.ReferenceEquals(e.Item, LoadCueHost)
                        && !string.IsNullOrEmpty(LoadCueChip);
                    if (showsLoadCue)
                    {
                        int cueChipWidth = Math.Max(34, Math.Min(66, (int)Math.Ceiling(e.Graphics.MeasureString(LoadCueChip, chipFont).Width) + 12));
                        int labelWidth = (int)Math.Ceiling(e.Graphics.MeasureString(label, e.TextFont).Width);
                        int cueChipX = chipRight - cueChipWidth;
                        if (textRect.X + labelWidth + 12 <= cueChipX - 8)
                        {
                            Rectangle cueChipRect = new Rectangle(cueChipX, Math.Max(3, (e.Item.Height - 15) / 2), cueChipWidth, 15);
                            DrawInstrumentChip(e.Graphics, chipFont, cueChipRect, LoadCueChip, Color.FromArgb(255, 245, 184, 64), 120);
                            chipRight = cueChipX - 4;
                            string cueText = "  |  " + LoadCue;
                            int cueWidth = (int)Math.Ceiling(e.Graphics.MeasureString(cueText, e.TextFont).Width);
                            if (!string.IsNullOrEmpty(LoadCue) && textRect.X + labelWidth + cueWidth <= chipRight - 8)
                            {
                                using (var cueFormat = new StringFormat())
                                using (var cueBrush = new SolidBrush(Color.FromArgb(206, e.Item.ForeColor.R, e.Item.ForeColor.G, e.Item.ForeColor.B)))
                                {
                                    cueFormat.FormatFlags = StringFormatFlags.NoWrap;
                                    cueFormat.LineAlignment = StringAlignment.Center;
                                    e.Graphics.TextRenderingHint = System.Drawing.Text.TextRenderingHint.ClearTypeGridFit;
                                    e.Graphics.DrawString(cueText, e.TextFont, cueBrush,
                                        new Rectangle(textRect.X + labelWidth, 0, cueWidth + 2, e.Item.Height), cueFormat);
                                }
                            }
                        }
                    }
                }

                // Center on the full item height: Bahnschrift/Cascadia metrics
                // sit high inside WinForms' Segoe-assumed text rectangle.
                Rectangle labelRect = new Rectangle(
                    textRect.X,
                    0,
                    Math.Max(24, chipRight - textRect.X - 8),
                    e.Item.Height);
                Color labelColor = showsHoverDetail
                    ? TextPaper
                    : Color.FromArgb(206, e.Item.ForeColor.R, e.Item.ForeColor.G, e.Item.ForeColor.B);
                using (var format = new StringFormat())
                using (var brush = new SolidBrush(labelColor))
                {
                    format.Trimming = StringTrimming.EllipsisCharacter;
                    format.FormatFlags = StringFormatFlags.NoWrap;
                    format.LineAlignment = StringAlignment.Center;
                    e.Graphics.TextRenderingHint = System.Drawing.Text.TextRenderingHint.ClearTypeGridFit;
                    e.Graphics.DrawString(label, e.TextFont, brush, labelRect, format);
                }
                return;
            }
            catch {}
        }

        if (e.Item.AccessibleName == "__flyout_command__")
        {
            try
            {
                Rectangle textRect = e.TextRectangle;
                int chipRight = GetSafeChipRight(e.Item);
                string chip = (e.Item.AccessibleDescription ?? "").Trim();
                bool hasChip = !string.IsNullOrWhiteSpace(chip);
                Rectangle chipRect = Rectangle.Empty;

                if (hasChip)
                {
                    using (var chipMeasureFont = ResolveEyebrowFont(FlyoutChipFontSize(e.Item.AccessibleName)))
                    {
                        int chipWidth = FlyoutChipWidth(e.Graphics, chipMeasureFont, e.Item.AccessibleName, chip);
                        int chipX = chipRight - chipWidth;
                        if (chipX > textRect.X + 68)
                        {
                            chipRect = new Rectangle(chipX, Math.Max(3, (e.Item.Height - 15) / 2), chipWidth, 15);
                        }
                    }
                }

                Rectangle labelRect = chipRect.IsEmpty
                    ? new Rectangle(textRect.X, 0, textRect.Width, e.Item.Height)
                    : new Rectangle(textRect.X, 0, Math.Max(18, chipRect.X - textRect.X - LabelChipGap), e.Item.Height);
                // Top-level command rows speak the SAME voice as every other
                // content row (item font, paper, original case) — the old
                // mono-caps treatment made them read as a third text system.
                using (var labelFormat = new StringFormat())
                using (var labelBrush = new SolidBrush(TextPaper))
                {
                    labelFormat.Trimming = StringTrimming.EllipsisCharacter;
                    labelFormat.FormatFlags = StringFormatFlags.NoWrap;
                    labelFormat.LineAlignment = StringAlignment.Center;
                    e.Graphics.TextRenderingHint = System.Drawing.Text.TextRenderingHint.ClearTypeGridFit;
                    e.Graphics.DrawString((e.Text ?? "").Trim(), e.TextFont, labelBrush, labelRect, labelFormat);
                }

                if (!chipRect.IsEmpty)
                {
                    Color tint = ChipTint(chip, e.Item.ForeColor);
                    using (var chipFont = ResolveEyebrowFont(FlyoutChipFontSize(e.Item.AccessibleName)))
                    {
                        DrawInstrumentChip(e.Graphics, chipFont, chipRect, chip.ToUpperInvariant(), tint, 118);
                    }
                }
                return;
            }
            catch {}
        }

        if (e.Item.AccessibleName == "__game_group_row__")
        {
            try
            {
                Rectangle textRect = e.TextRectangle;
                // Uniform emphasis: ALL content rows are paper, one voice, one
                // weight. Game identity lives in the medallion and chips;
                // per-row accent text read as inconsistency, not identity.
                Color labelColor = TextPaper;
                Rectangle labelRect = new Rectangle(textRect.X, 0, Math.Max(18, textRect.Width - 8), e.Item.Height);
                using (var labelFormat = new StringFormat())
                using (var labelBrush = new SolidBrush(labelColor))
                {
                    labelFormat.Trimming = StringTrimming.EllipsisCharacter;
                    labelFormat.FormatFlags = StringFormatFlags.NoWrap;
                    labelFormat.LineAlignment = StringAlignment.Center;
                    e.Graphics.TextRenderingHint = System.Drawing.Text.TextRenderingHint.ClearTypeGridFit;
                    e.Graphics.DrawString((e.Text ?? "").Trim(), e.TextFont, labelBrush, labelRect, labelFormat);
                }
                return;
            }
            catch {}
        }

        if (e.Item.AccessibleName == "__category_header__" || e.Item.AccessibleName == "__section_header__")
        {
            try
            {
                Rectangle textRect = e.TextRectangle;
                int chipRight = GetSafeChipRight(e.Item);
                string chipRaw = e.Item.AccessibleDescription ?? "";
                string[] chips = chipRaw.Split(new char[] { '|' }, StringSplitOptions.RemoveEmptyEntries);
                bool isSectionHeader = e.Item.AccessibleName == "__section_header__";
                bool isCategoryHeader = e.Item.AccessibleName == "__category_header__";
                // Section titles read as TITLES: category bands render in the
                // Bahnschrift display voice, larger than the rows they label,
                // in their accent color. Only minor section eyebrows (Actions/
                // Settings groupings) stay small etched mono.
                float labelSize = isSectionHeader ? 8.4f : 11.6f;
                int labelAlpha = isSectionHeader ? 232 : 255;
                Color labelColor = isCategoryHeader
                    ? MixColor(e.Item.ForeColor, TextPaper, 0.22)
                    : MixColor(TextMist, e.Item.ForeColor, 0.30);

                using (var chipFont = ResolveEyebrowFont(6.6f))
                using (var chipTextBrush = new SolidBrush(Color.FromArgb(225, 228, 246, 242)))
                using (var chipFormat = new StringFormat())
                {
                    chipFormat.Alignment = StringAlignment.Center;
                    chipFormat.LineAlignment = StringAlignment.Center;
                    chipFormat.Trimming = StringTrimming.EllipsisCharacter;
                    chipFormat.FormatFlags = StringFormatFlags.NoWrap;

                    for (int i = chips.Length - 1; i >= 0; i--)
                    {
                        string chip = chips[i].Trim();
                        if (string.IsNullOrWhiteSpace(chip)) continue;
                        SizeF chipSize = e.Graphics.MeasureString(chip, chipFont);
                        int chipWidth = Math.Max(38, Math.Min(72, (int)Math.Ceiling(chipSize.Width) + 12));
                        int chipX = chipRight - chipWidth;
                        if (chipX <= textRect.X + 68) continue;

                        Rectangle chipRect = new Rectangle(chipX, Math.Max(3, (e.Item.Height - 15) / 2), chipWidth, 15);
                        Color tint = ChipTint(chip, e.Item.ForeColor);
                        DrawInstrumentChip(e.Graphics, chipFont, chipRect, chip, tint, 110);
                        chipRight = chipX - 4;
                    }
                }

                // Headers are LABELS, not rows: flush-left of the icon column
                // (breaking the content indent line) with a trailing hairline
                // rule to the right edge — the strongest non-clickable cue.
                string headerText = (e.Item.Text ?? "").Trim().ToUpperInvariant();
                int headerX = 10;
                using (var labelFormat = new StringFormat())
                using (var labelFont = isCategoryHeader
                    ? ResolveHeroFont(labelSize, FontStyle.Bold)
                    : ResolveEyebrowFont(labelSize))
                using (var labelBrush = new SolidBrush(Color.FromArgb(labelAlpha, labelColor.R, labelColor.G, labelColor.B)))
                {
                    labelFormat.Trimming = StringTrimming.EllipsisCharacter;
                    labelFormat.FormatFlags = StringFormatFlags.NoWrap;
                    labelFormat.LineAlignment = StringAlignment.Center;
                    e.Graphics.TextRenderingHint = System.Drawing.Text.TextRenderingHint.ClearTypeGridFit;

                    SizeF headerSize = e.Graphics.MeasureString(headerText, labelFont);
                    Rectangle labelRect = new Rectangle(
                        headerX,
                        0,
                        Math.Max(22, Math.Min((int)Math.Ceiling(headerSize.Width) + 6, chipRight - headerX - 8)),
                        e.Item.Height);
                    e.Graphics.DrawString(headerText, labelFont, labelBrush, labelRect, labelFormat);

                    int ruleStart = labelRect.X + labelRect.Width + 8;
                    int ruleEnd = chipRight - 6;
                    if (ruleEnd > ruleStart + 12)
                    {
                        Color tint = e.Item.ForeColor;
                        using (var rulePen = new Pen(Color.FromArgb(isCategoryHeader ? 72 : 44, tint.R, tint.G, tint.B), 1f))
                        {
                            int ruleY = e.Item.Height / 2;
                            e.Graphics.DrawLine(rulePen, ruleStart, ruleY, ruleEnd, ruleY);
                        }
                    }
                }
                return;
            }
            catch {}
        }

        if (e.Item.AccessibleName == "__game_flyout_header__")
        {
            try
            {
                string rawText = e.Item.Text ?? "";
                string[] parts = rawText.Split('|');
                string labelText = parts.Length > 0 ? parts[0].Trim() : rawText.Trim();
                if (parts.Length > 1 && !string.IsNullOrWhiteSpace(parts[1]))
                {
                    labelText = labelText + "  |  " + parts[1].Trim();
                }

                Rectangle textRect = e.TextRectangle;
                int chipRight = GetSafeChipRight(e.Item);
                string chipRaw = e.Item.AccessibleDescription ?? "";
                string[] chips = chipRaw.Split(new char[] { '|' }, StringSplitOptions.RemoveEmptyEntries);

                // Repaint the header surface with the literal ink color. The
                // disabled-item pipeline runs near-black BackColors through a
                // ControlPaint-style adjustment that turns them system-gray
                // (a red BackColor renders faithfully; ink does not), so the
                // item's BackColor cannot be trusted here.
                using (var headerBack = new SolidBrush(Color.FromArgb(255, 4, 15, 18)))
                {
                    e.Graphics.FillRectangle(headerBack, -4, -2, GetSafeItemWidth(e.Item) + 8, e.Item.Height + 4);
                }

                using (var chipFont = ResolveEyebrowFont(FlyoutChipFontSize(e.Item.AccessibleName)))
                using (var chipTextBrush = new SolidBrush(Color.FromArgb(230, 228, 246, 242)))
                using (var chipFormat = new StringFormat())
                {
                    chipFormat.Alignment = StringAlignment.Center;
                    chipFormat.LineAlignment = StringAlignment.Center;
                    chipFormat.Trimming = StringTrimming.EllipsisCharacter;
                    chipFormat.FormatFlags = StringFormatFlags.NoWrap;

                    for (int i = chips.Length - 1; i >= 0; i--)
                    {
                        string chip = chips[i].Trim();
                        if (string.IsNullOrWhiteSpace(chip)) continue;
                        int chipWidth = FlyoutChipWidth(e.Graphics, chipFont, e.Item.AccessibleName, chip);
                        int chipX = chipRight - chipWidth;
                        if (chipX <= textRect.X + 86) continue;

                        Rectangle chipRect = new Rectangle(chipX, Math.Max(3, (e.Item.Height - 15) / 2), chipWidth, 15);
                        Color tint = ChipTint(chip, e.Item.ForeColor);
                        DrawInstrumentChip(e.Graphics, chipFont, chipRect, chip, tint, 118);
                        chipRight = chipX - 4;
                    }
                }

                Rectangle labelRect = new Rectangle(
                    textRect.X,
                    0,
                    Math.Max(22, chipRight - textRect.X - 8),
                    e.Item.Height);
                using (var labelFormat = new StringFormat())
                using (var labelFont = ResolveEyebrowFont(8.4f))
                using (var labelBrush = new SolidBrush(MixColor(e.Item.ForeColor, TextPaper, 0.55)))
                {
                    labelFormat.Trimming = StringTrimming.EllipsisCharacter;
                    labelFormat.FormatFlags = StringFormatFlags.NoWrap;
                    labelFormat.LineAlignment = StringAlignment.Center;
                    e.Graphics.TextRenderingHint = System.Drawing.Text.TextRenderingHint.ClearTypeGridFit;
                    e.Graphics.DrawString(labelText.ToUpperInvariant(), labelFont, labelBrush, labelRect, labelFormat);
                }
                return;
            }
            catch {}
        }

        if (e.Item.AccessibleName == "__profile_menu_item__" || e.Item.AccessibleName == "__backup_menu_item__")
        {
            try
            {
                string chipRaw = e.Item.AccessibleDescription ?? "";
                string[] chips = chipRaw.Split(new char[] { '|' }, StringSplitOptions.RemoveEmptyEntries);
                bool hasChip = chips.Length > 0;
                Rectangle textRect = e.TextRectangle;
                int chipRight = GetSafeChipRight(e.Item);
                if (hasChip)
                {
                    using (var chipMeasureFont = ResolveEyebrowFont(FlyoutChipFontSize(e.Item.AccessibleName)))
                    {
                        for (int i = chips.Length - 1; i >= 0; i--)
                        {
                            string chip = chips[i].Trim();
                            if (string.IsNullOrWhiteSpace(chip)) continue;
                            int chipWidth = FlyoutChipWidth(e.Graphics, chipMeasureFont, e.Item.AccessibleName, chip);
                            int chipX = chipRight - chipWidth;
                            if (chipX <= textRect.X + 18) continue;
                            chipRight = chipX - 4;
                        }
                    }
                }

                Rectangle labelRect = hasChip
                    ? new Rectangle(textRect.X, 0, Math.Max(18, chipRight - textRect.X - 8), e.Item.Height)
                    : new Rectangle(textRect.X, 0, textRect.Width, e.Item.Height);
                using (var format = new StringFormat())
                {
                    format.Trimming = StringTrimming.EllipsisCharacter;
                    format.FormatFlags = StringFormatFlags.NoWrap;
                    format.LineAlignment = StringAlignment.Center;
                    Color rowTextColor = e.Item.AccessibleName == "__backup_menu_item__"
                        ? TextMist
                        : TextPaper;
                    using (var brush = new SolidBrush(rowTextColor))
                    {
                        e.Graphics.TextRenderingHint = System.Drawing.Text.TextRenderingHint.ClearTypeGridFit;
                        e.Graphics.DrawString(e.Text, e.TextFont, brush, labelRect, format);
                    }
                }

                if (hasChip)
                {
                    Color tint = e.Item.ForeColor;
                    var profileMenuItem = e.Item as ToolStripMenuItem;
                    bool isActiveProfileChip = profileMenuItem != null && profileMenuItem.Checked;
                    double chipWave = (Math.Sin(PulseFrame / 4.5) + 1.0) / 2.0;
                    int chipFillAlpha = isActiveProfileChip ? 72 + (int)(chipWave * 24) : 62;
                    int chipFadeAlpha = isActiveProfileChip ? 26 + (int)(chipWave * 16) : 22;
                    int chipEdgeAlpha = isActiveProfileChip ? 105 + (int)(chipWave * 70) : 90;
                    using (var chipFont = ResolveEyebrowFont(FlyoutChipFontSize(e.Item.AccessibleName)))
                    using (var chipTextBrush = new SolidBrush(Color.FromArgb(230, 228, 246, 242)))
                    using (var chipFormat = new StringFormat())
                    {
                        chipFormat.Alignment = StringAlignment.Center;
                        chipFormat.LineAlignment = StringAlignment.Center;
                        chipFormat.Trimming = StringTrimming.EllipsisCharacter;
                        chipFormat.FormatFlags = StringFormatFlags.NoWrap;
                        chipRight = GetSafeChipRight(e.Item);
                        for (int i = chips.Length - 1; i >= 0; i--)
                        {
                            string chip = chips[i].Trim();
                            if (string.IsNullOrWhiteSpace(chip)) continue;
                            int chipWidth = FlyoutChipWidth(e.Graphics, chipFont, e.Item.AccessibleName, chip);
                            int chipX = chipRight - chipWidth;
                            if (chipX <= textRect.X + 18) continue;
                            Rectangle chipRect = new Rectangle(
                                chipX,
                                Math.Max(3, (e.Item.Height - 15) / 2),
                                chipWidth,
                                15);

                            Color chipColor = ChipTint(chip, tint);
                            DrawInstrumentChip(e.Graphics, chipFont, chipRect, chip, chipColor, chipEdgeAlpha);
                            if (isActiveProfileChip && chipRect.Width > 26)
                            {
                                int sweepWidth = Math.Max(10, Math.Min(22, chipRect.Width / 2));
                                int sweepTravel = Math.Max(1, chipRect.Width - sweepWidth - 8);
                                int chipSweepX = chipRect.X + 4 + ((PulseFrame * 4) % sweepTravel);
                                using (var chipSweepPen = new Pen(Color.FromArgb(68 + (int)(chipWave * 54), 228, 246, 242), 1.0f))
                                {
                                    chipSweepPen.StartCap = LineCap.Round;
                                    chipSweepPen.EndCap = LineCap.Round;
                                    e.Graphics.DrawLine(chipSweepPen, chipSweepX, chipRect.Y + 2, Math.Min(chipRect.Right - 4, chipSweepX + sweepWidth), chipRect.Y + 2);
                                }
                            }
                            chipRight = chipX - 4;
                        }
                    }
                }
                return;
            }
            catch {}
        }

        e.Graphics.TextRenderingHint = System.Drawing.Text.TextRenderingHint.ClearTypeGridFit;
        base.OnRenderItemText(e);
    }

    // Helper: Fill rounded rectangle
    private static void FillRoundRect(Graphics g, Brush brush, Rectangle r, int radius)
    {
        using (var path = RoundRectPath(r, radius))
        {
            g.FillPath(brush, path);
        }
    }

    // Helper: Draw rounded rectangle
    private static void DrawRoundRect(Graphics g, Pen pen, Rectangle r, int radius)
    {
        using (var path = RoundRectPath(r, radius))
        {
            g.DrawPath(pen, path);
        }
    }

    private static GraphicsPath RoundRectPath(Rectangle r, int radius)
    {
        int d = radius * 2;
        var path = new GraphicsPath();
        path.AddArc(r.X, r.Y, d, d, 180, 90);
        path.AddArc(r.Right - d, r.Y, d, d, 270, 90);
        path.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
        path.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
        path.CloseFigure();
        return path;
    }

    // Tray typography uses the Windows UI face everywhere; size and weight
    // carry hierarchy instead of switching families between rows.
    // Segoe-only type system by design (see the static test pins that forbid
    // Bahnschrift/Cascadia/Consolas). The Variable optical families are
    // Win11-stock refinements of the same voice: Display tightens the hero,
    // Small keeps 7-10pt eyebrow caps open and legible. Both fall back to
    // classic Segoe UI on older builds.
    // Display face: Bahnschrift (Windows-native DIN) gives headers the
    // engraved-faceplate voice the computa GUI uses; eyebrows/chips/readouts
    // run in Cascadia Mono so every label reads as instrument etching.
    private static readonly string[] HeroFontStack = new[] {
        "Bahnschrift", "Segoe UI Variable Display", "Segoe UI"
    };
    private static readonly string[] EyebrowFontStack = new[] {
        "Cascadia Mono SemiBold", "Cascadia Mono", "Consolas", "Segoe UI"
    };

    private static Font ResolveFontStack(string[] families, float size, FontStyle style)
    {
        foreach (var fam in families)
        {
            try
            {
                var f = new Font(fam, size, style);
                if (string.Equals(f.FontFamily.Name, fam, StringComparison.OrdinalIgnoreCase))
                    return f;
                string root = fam.Split(' ')[0];
                if (f.FontFamily.Name.StartsWith(root, StringComparison.OrdinalIgnoreCase))
                    return f;
                f.Dispose();
            }
            catch {}
        }
        return new Font("Segoe UI", size, style);
    }

    public static Font ResolveHeroFont(float size, FontStyle style)
    {
        return ResolveFontStack(HeroFontStack, size, style);
    }
    public static Font ResolveEyebrowFont(float size)
    {
        return ResolveFontStack(EyebrowFontStack, size, FontStyle.Bold);
    }
}

// The root menu as squares. Every square is still an ordinary menu item, so
// its click, flyout, hover detail and the search filter work as they did;
// this strip only decides where items go. Runs of square items fill rows from
// the left, and every other item (banner, status strips, search box, section
// and category headers, separators) keeps a full row of its own, which is
// what splits the squares into their sections.
public class TileMenuStrip : ContextMenuStrip
{
    public const int EdgePadding = 12;
    public const int Gap = 8;
    public const int Columns = 5;
    public const int ColumnsWhenTooTall = 6;

    private sealed class TileEngine : System.Windows.Forms.Layout.LayoutEngine
    {
        public override bool Layout(object container, LayoutEventArgs e)
        {
            ((TileMenuStrip)container).Arrange(true);
            return false;
        }
    }

    // Shared and created with the type: the base constructor already asks for
    // the layout engine, before any field of this instance could be assigned.
    private static readonly TileEngine Engine = new TileEngine();
    private int columns = Columns;

    public override System.Windows.Forms.Layout.LayoutEngine LayoutEngine { get { return Engine; } }

    // The stock menu indents everything that is not a menu row by the width
    // of its icon column, and moves menu rows back by the same amount every
    // time their bounds are set. With no indent, items stay where Arrange
    // puts them.
    protected override Padding DefaultPadding { get { return new Padding(0, 2, 0, 2); } }

    public static bool IsTile(ToolStripItem item)
    {
        if (!(item is ToolStripMenuItem) || !(item.Owner is TileMenuStrip)) return false;
        string name = item.AccessibleName;
        return name == "__profile_menu_item__" || name == "__game_group_row__" ||
            name == "__flyout_command__" || name == "__menu_command__";
    }

    public int TileSize
    {
        get { return (MenuWidth() - 2 * EdgePadding - (columns - 1) * Gap) / columns; }
    }

    private int MenuWidth()
    {
        return MaximumSize.Width > 0 ? MaximumSize.Width : 520;
    }

    public override Size GetPreferredSize(Size proposedSize)
    {
        columns = Columns;
        int height = Arrange(false);
        // Taller than the screen: one more column makes every square smaller.
        Screen screen = Visible ? Screen.FromRectangle(Bounds) : Screen.FromPoint(Cursor.Position);
        if (height > screen.WorkingArea.Height)
        {
            columns = ColumnsWhenTooTall;
            height = Arrange(false);
        }
        return new Size(MenuWidth(), height);
    }

    // One pass gives both the height the menu asks for and the placement, so
    // the two cannot disagree. Returns the height of the arranged menu.
    private int Arrange(bool place)
    {
        int width = MenuWidth();
        int tile = TileSize;
        int y = Padding.Top;
        int column = 0;
        foreach (ToolStripItem item in Items)
        {
            if (!item.Available) continue;
            if (IsTile(item))
            {
                if (column == columns) { column = 0; y += tile + Gap; }
                if (place) Place(item, EdgePadding + column * (tile + Gap), y, tile, tile);
                column++;
                continue;
            }
            if (column > 0) { column = 0; y += tile + Gap; }

            Size size = item.AutoSize ? item.GetPreferredSize(Size.Empty) : item.Size;
            int x = item.Margin.Left;
            if (item is ToolStripMenuItem)
            {
                // Every row spans the menu; a fixed-size row (the header)
                // keeps only its height.
                size.Width = width;
            }
            else if (!(item is ToolStripSeparator))
            {
                // The search box lines up with the squares.
                x += EdgePadding;
                size.Width = width - 2 * EdgePadding - item.Margin.Horizontal;
            }
            y += item.Margin.Top;
            if (place) Place(item, x, y, size.Width, size.Height);
            y += size.Height + item.Margin.Bottom;
        }
        if (column > 0) y += tile + Gap;
        return y + Padding.Bottom;
    }

    private void Place(ToolStripItem item, int x, int y, int width, int height)
    {
        if (item.Width != width || item.Height != height) item.Size = new Size(width, height);
        if (item.Bounds.X != x || item.Bounds.Y != y) SetItemLocation(item, new Point(x, y));
    }
}

// The games' own logos, read out of the executables installed on this PC and
// kept as PNG files beside the tray's settings. Nothing ships with the tray
// and nothing is downloaded: a game that is not installed has no logo here.
public static class GameLogo
{
    [System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)]
    private static extern uint PrivateExtractIcons(string file, int index, int width, int height, IntPtr[] icons, uint[] ids, uint count, uint flags);

    [System.Runtime.InteropServices.DllImport("user32.dll")]
    private static extern bool DestroyIcon(IntPtr icon);

    // The install folder and up to four folders below it, nearest level
    // first, without following links.
    private static string FindExecutable(string root, string name)
    {
        var level = new System.Collections.Generic.List<string> { root };
        for (int depth = 0; depth <= 4 && level.Count > 0; depth++)
        {
            var next = new System.Collections.Generic.List<string>();
            foreach (string folder in level)
            {
                string candidate = System.IO.Path.Combine(folder, name);
                if (System.IO.File.Exists(candidate)) return candidate;
                try
                {
                    foreach (string sub in System.IO.Directory.GetDirectories(folder))
                    {
                        if ((System.IO.File.GetAttributes(sub) & System.IO.FileAttributes.ReparsePoint) == 0) next.Add(sub);
                    }
                }
                catch (UnauthorizedAccessException) { }  // a folder this account may not list
                catch (System.IO.IOException) { }        // a folder that went away or cannot be read
            }
            level = next;
        }
        return null;
    }

    // The largest icon the executable carries, up to 256 pixels.
    private static bool Save(string executable, string pngPath)
    {
        return Save(executable, 0, pngPath);
    }

    // The icon at that index of an .exe, .dll or .ico file, up to 256 pixels.
    private static bool Save(string iconFile, int index, string pngPath)
    {
        var icons = new IntPtr[1];
        var ids = new uint[1];
        uint found = PrivateExtractIcons(iconFile, index, 256, 256, icons, ids, 1, 0);
        if (found == 0 || found == 0xFFFFFFFF || icons[0] == IntPtr.Zero) return false;
        try
        {
            using (Icon icon = Icon.FromHandle(icons[0]))
            using (Bitmap picture = icon.ToBitmap())
            {
                picture.Save(pngPath, System.Drawing.Imaging.ImageFormat.Png);
            }
        }
        finally
        {
            DestroyIcon(icons[0]);
        }
        return true;
    }

    // Off the UI thread, because finding an executable walks a game's folders
    // on disk. Each entry is "install folder|executable name|png path"; the
    // result is the png paths written. A game whose executable is not newer
    // than its png is left alone.
    public static System.Threading.Tasks.Task<string[]> SaveAllAsync(string[] entries)
    {
        return SaveAllAsync(entries, new string[0], new string[0]);
    }

    // Then, for the games the backend did not find installed (a game with no
    // detection rule, such as one a user wrote a profile for), the icon of
    // the game's own shortcut in the given folders: a launcher's desktop
    // .lnk or a Steam .url. Each want is "exe;exe|name;name|png path"; a
    // shortcut matches when its target is one of the executables or its
    // name is one of the names (letters and digits only, any case).
    public static System.Threading.Tasks.Task<string[]> SaveAllAsync(string[] entries, string[] shortcutFolders, string[] shortcutWants)
    {
        return System.Threading.Tasks.Task.Run(() =>
        {
            var written = new System.Collections.Generic.List<string>();
            foreach (string entry in entries)
            {
                string[] parts = entry.Split('|');
                string executable = FindExecutable(parts[0], parts[1]);
                if (executable == null) continue;
                if (System.IO.File.Exists(parts[2]) &&
                    System.IO.File.GetLastWriteTimeUtc(parts[2]) >= System.IO.File.GetLastWriteTimeUtc(executable)) continue;
                if (Save(executable, parts[2])) written.Add(parts[2]);
            }
            if (shortcutWants.Length == 0) return written.ToArray();

            var shortcuts = new System.Collections.Generic.List<Shortcut>();
            foreach (string folder in shortcutFolders)
            {
                foreach (string file in ListShortcutFiles(folder))
                {
                    Shortcut shortcut = ReadShortcut(file);
                    if (shortcut != null) shortcuts.Add(shortcut);
                }
            }
            foreach (string want in shortcutWants)
            {
                string[] parts = want.Split('|');
                string png = parts[2];
                if (written.Contains(png)) continue;
                var exes = new System.Collections.Generic.HashSet<string>(
                    parts[0].Split(new char[] { ';' }, StringSplitOptions.RemoveEmptyEntries), StringComparer.OrdinalIgnoreCase);
                var names = new System.Collections.Generic.HashSet<string>();
                foreach (string name in parts[1].Split(new char[] { ';' }, StringSplitOptions.RemoveEmptyEntries))
                {
                    string key = NameKey(name);
                    if (key.Length >= 3) names.Add(key);
                }
                // The target executable wins, then the same name, then a name
                // that starts with the other ("Overwatch" for "Overwatch 2",
                // "PUBG: BATTLEGROUNDS" for "PUBG"), the shortest first so a
                // game's own shortcut beats its "... Modkit" or "... Editor".
                Shortcut byExe = null, byName = null, byPrefix = null;
                foreach (Shortcut shortcut in shortcuts)
                {
                    if (shortcut.Target.Length > 0 && exes.Contains(System.IO.Path.GetFileName(shortcut.Target))) { byExe = shortcut; break; }
                    if (byName == null && names.Contains(shortcut.NameKey)) byName = shortcut;
                    if (shortcut.NameKey.Length < 4 || (byPrefix != null && byPrefix.NameKey.Length <= shortcut.NameKey.Length)) continue;
                    foreach (string name in names)
                    {
                        if (name.Length >= 4 && (shortcut.NameKey.StartsWith(name, StringComparison.Ordinal) || name.StartsWith(shortcut.NameKey, StringComparison.Ordinal)))
                        {
                            byPrefix = shortcut;
                            break;
                        }
                    }
                }
                Shortcut match = byExe ?? byName ?? byPrefix;
                if (match == null || !System.IO.File.Exists(match.IconFile)) continue;
                if (System.IO.File.Exists(png) &&
                    System.IO.File.GetLastWriteTimeUtc(png) >= System.IO.File.GetLastWriteTimeUtc(match.IconFile)) continue;
                if (Save(match.IconFile, match.IconIndex, png)) written.Add(png);
            }
            return written.ToArray();
        });
    }

    private sealed class Shortcut
    {
        public string NameKey;
        public string Target = "";
        public string IconFile = "";
        public int IconIndex;
    }

    private static string NameKey(string name)
    {
        var key = new System.Text.StringBuilder();
        foreach (char c in name.ToLowerInvariant())
        {
            if (char.IsLetterOrDigit(c)) key.Append(c);
        }
        return key.ToString();
    }

    // .lnk and .url files in the folder and up to four folders below it,
    // without following links.
    private static System.Collections.Generic.List<string> ListShortcutFiles(string root)
    {
        var files = new System.Collections.Generic.List<string>();
        if (string.IsNullOrEmpty(root) || !System.IO.Directory.Exists(root)) return files;
        var level = new System.Collections.Generic.List<string> { root };
        for (int depth = 0; depth <= 4 && level.Count > 0; depth++)
        {
            var next = new System.Collections.Generic.List<string>();
            foreach (string folder in level)
            {
                try
                {
                    foreach (string file in System.IO.Directory.GetFiles(folder))
                    {
                        string extension = System.IO.Path.GetExtension(file).ToLowerInvariant();
                        if (extension == ".lnk" || extension == ".url") files.Add(file);
                    }
                    foreach (string sub in System.IO.Directory.GetDirectories(folder))
                    {
                        if ((System.IO.File.GetAttributes(sub) & System.IO.FileAttributes.ReparsePoint) == 0) next.Add(sub);
                    }
                }
                catch (UnauthorizedAccessException) { }  // a folder this account may not list
                catch (System.IO.IOException) { }        // a folder that went away or cannot be read
            }
            level = next;
        }
        return files;
    }

    [ComImport, Guid("00021401-0000-0000-C000-000000000046")]
    private class ShellLinkObject { }

    // Only the members up to GetIconLocation, in the interface's order.
    [ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("000214F9-0000-0000-C000-000000000046")]
    private interface IShellLinkW
    {
        void GetPath([Out, MarshalAs(UnmanagedType.LPWStr)] System.Text.StringBuilder file, int size, IntPtr findData, uint flags);
        void GetIDList(out IntPtr idList);
        void SetIDList(IntPtr idList);
        void GetDescription([Out, MarshalAs(UnmanagedType.LPWStr)] System.Text.StringBuilder name, int size);
        void SetDescription([MarshalAs(UnmanagedType.LPWStr)] string name);
        void GetWorkingDirectory([Out, MarshalAs(UnmanagedType.LPWStr)] System.Text.StringBuilder dir, int size);
        void SetWorkingDirectory([MarshalAs(UnmanagedType.LPWStr)] string dir);
        void GetArguments([Out, MarshalAs(UnmanagedType.LPWStr)] System.Text.StringBuilder args, int size);
        void SetArguments([MarshalAs(UnmanagedType.LPWStr)] string args);
        void GetHotkey(out short hotkey);
        void SetHotkey(short hotkey);
        void GetShowCmd(out int showCmd);
        void SetShowCmd(int showCmd);
        void GetIconLocation([Out, MarshalAs(UnmanagedType.LPWStr)] System.Text.StringBuilder iconPath, int size, out int iconIndex);
    }

    // A shortcut's target and the icon it shows. Null for a file that cannot
    // be read as one (any shortcut on the desktop may be broken or foreign).
    private static Shortcut ReadShortcut(string file)
    {
        var shortcut = new Shortcut { NameKey = NameKey(System.IO.Path.GetFileNameWithoutExtension(file)) };
        try
        {
            if (file.EndsWith(".url", StringComparison.OrdinalIgnoreCase))
            {
                foreach (string line in System.IO.File.ReadAllLines(file))
                {
                    if (line.StartsWith("IconFile=", StringComparison.OrdinalIgnoreCase)) shortcut.IconFile = line.Substring(9).Trim();
                    else if (line.StartsWith("IconIndex=", StringComparison.OrdinalIgnoreCase)) int.TryParse(line.Substring(10).Trim(), out shortcut.IconIndex);
                }
            }
            else
            {
                object link = new ShellLinkObject();
                try
                {
                    ((System.Runtime.InteropServices.ComTypes.IPersistFile)link).Load(file, 0);
                    var text = new System.Text.StringBuilder(1024);
                    ((IShellLinkW)link).GetPath(text, text.Capacity, IntPtr.Zero, 0);
                    shortcut.Target = text.ToString();
                    text.Clear();
                    int index;
                    ((IShellLinkW)link).GetIconLocation(text, text.Capacity, out index);
                    shortcut.IconFile = text.ToString();
                    shortcut.IconIndex = index;
                }
                finally
                {
                    Marshal.ReleaseComObject(link);
                }
                if (shortcut.IconFile.Length == 0) { shortcut.IconFile = shortcut.Target; shortcut.IconIndex = 0; }
            }
        }
        catch (Exception) { return null; }
        shortcut.IconFile = Environment.ExpandEnvironmentVariables(shortcut.IconFile);
        return shortcut;
    }

    // Read into memory, so the file is not held open, and scaled once to the
    // size squares draw from, keeping its proportions.
    public static Image Load(string pngPath)
    {
        const int side = 96;
        using (var stream = new System.IO.MemoryStream(System.IO.File.ReadAllBytes(pngPath)))
        using (Image source = Image.FromStream(stream))
        {
            double scale = Math.Min((double)side / source.Width, (double)side / source.Height);
            int width = Math.Max(1, (int)Math.Round(source.Width * scale));
            int height = Math.Max(1, (int)Math.Round(source.Height * scale));
            var scaled = new Bitmap(side, side, System.Drawing.Imaging.PixelFormat.Format32bppPArgb);
            using (Graphics g = Graphics.FromImage(scaled))
            {
                g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                g.PixelOffsetMode = PixelOffsetMode.HighQuality;
                g.DrawImage(source, new Rectangle((side - width) / 2, (side - height) / 2, width, height));
            }
            return scaled;
        }
    }
}

public class DarkColorTable : ProfessionalColorTable
{
    public override Color MenuBorder { get { return Color.FromArgb(255, 26, 88, 90); } }
    public override Color MenuItemBorder { get { return Color.Transparent; } }
    public override Color MenuItemSelected { get { return Color.FromArgb(255, 20, 66, 74); } }
    public override Color MenuItemSelectedGradientBegin { get { return Color.FromArgb(255, 13, 42, 50); } }
    public override Color MenuItemSelectedGradientEnd { get { return Color.FromArgb(255, 13, 42, 50); } }
    public override Color MenuItemPressedGradientBegin { get { return Color.FromArgb(255, 11, 35, 42); } }
    public override Color MenuItemPressedGradientEnd { get { return Color.FromArgb(255, 11, 35, 42); } }
    public override Color MenuStripGradientBegin { get { return Color.FromArgb(255, 7, 24, 29); } }
    public override Color MenuStripGradientEnd { get { return Color.FromArgb(255, 7, 24, 29); } }
    public override Color ToolStripDropDownBackground { get { return Color.FromArgb(255, 7, 24, 29); } }
    public override Color ImageMarginGradientBegin { get { return Color.FromArgb(255, 7, 24, 29); } }
    public override Color ImageMarginGradientMiddle { get { return Color.FromArgb(255, 7, 24, 29); } }
    public override Color ImageMarginGradientEnd { get { return Color.FromArgb(255, 7, 24, 29); } }
    public override Color SeparatorDark { get { return Color.FromArgb(255, 13, 42, 50); } }
    public override Color SeparatorLight { get { return Color.Transparent; } }
    public override Color CheckBackground { get { return Color.FromArgb(255, 13, 42, 50); } }
    public override Color CheckSelectedBackground { get { return Color.FromArgb(255, 16, 52, 60); } }
    public override Color CheckPressedBackground { get { return Color.FromArgb(255, 11, 35, 42); } }
}
"@ -ReferencedAssemblies System.Windows.Forms,System.Drawing -ErrorAction SilentlyContinue

# ============================================================================
# ICON STATE MANAGEMENT
# ============================================================================

# Cached shared fonts (disposed in finally block).
# Tray type system: Segoe UI everywhere, with scale/weight/color carrying
# hierarchy. The scale is a pyramid that keeps content above wayfinding:
#   hero 13.0 bold > game/menu rows 11.25 > category eyebrows 10.8 (accent
#   caps) > section eyebrows 9.8 (dim caps) > chips ~7 (caps).
# Section/category headers deliberately render SMALLER than the rows they
# label - the accent rail, tick, and rule carry the banding, so the label
# can stay quiet instead of shouting over the game names.
$script:FontNormal  = New-Object System.Drawing.Font("Segoe UI", 10.0)
$script:FontBold    = New-Object System.Drawing.Font("Segoe UI", 10.0, [System.Drawing.FontStyle]::Bold)
$script:FontEyebrow = [DarkThemeRenderer]::ResolveEyebrowFont(8.6)
$script:FontHero    = [DarkThemeRenderer]::ResolveHeroFont(13.0, [System.Drawing.FontStyle]::Bold)
# Content rows speak the Bahnschrift display voice (Segoe fallback via the
# resolver) — plain Segoe rows were what kept the menu looking stock-Windows.
$script:FontMenuRow = [DarkThemeRenderer]::ResolveHeroFont(10.6, [System.Drawing.FontStyle]::Regular)
# The Actions and Settings flyouts are plain lists of commands, read at a
# glance, so their rows are a step larger than the other content rows.
$script:FontCommandRow = [DarkThemeRenderer]::ResolveHeroFont(11.6, [System.Drawing.FontStyle]::Regular)
$script:FontMenuRowBold = [DarkThemeRenderer]::ResolveHeroFont(10.6, [System.Drawing.FontStyle]::Bold)
$script:FontSectionHeader = [DarkThemeRenderer]::ResolveEyebrowFont(9.8)
$script:FontCategoryHeader = [DarkThemeRenderer]::ResolveEyebrowFont(10.8)
$script:FontMono    = [DarkThemeRenderer]::ResolveEyebrowFont(8.4)

$script:TrayMenuPreferredWidth = 520
$script:TrayMenuMinimumWidth = 420
$script:TrayMenuScreenMargin = 48
$script:IconState = "Idle"
$script:ApplyAnimTimer = $null
$script:TrayMenuPulseTimer = $null
$script:TrayMenuPulseFrame = 0
$script:StartupIconHealTimer = $null
$script:StartupIconHealAttempts = 0
$script:ProcessGuardTimer = $null
$script:MutatingOperationInProgress = $false
$script:MenuStateInitialized = $false
$script:LastRenderedActiveProfile = $null
$script:AboutForm = $null

function Set-IconSafe {
    <#
    .SYNOPSIS
    Safely swaps the tray icon, disposing the old one only after the new one is assigned.
    #>
    param([System.Drawing.Icon]$NewIcon)

    if (-not $script:notifyIcon -or -not $NewIcon) { return }
    $oldIcon = $script:notifyIcon.Icon
    $script:notifyIcon.Icon = $NewIcon
    # Dispose old icon AFTER new one is assigned — prevents race with animation timer
    if ($oldIcon -and $oldIcon -ne $NewIcon) {
        try { $oldIcon.Dispose() } catch {}
    }
}

function Set-MenuItemImageSafe {
    <#
    .SYNOPSIS
    Replaces a ToolStrip item's image and disposes the previous one.
    #>
    param(
        [System.Windows.Forms.ToolStripItem]$Item,
        [AllowNull()][System.Drawing.Image]$NewImage
    )

    if (-not $Item) {
        if ($NewImage) {
            try { $NewImage.Dispose() } catch {}
        }
        return
    }

    $oldImage = $Item.Image
    $Item.Image = $NewImage

    if ($oldImage -and -not [object]::ReferenceEquals($oldImage, $NewImage)) {
        try { $oldImage.Dispose() } catch {}
    }
}

function Set-TrayCommandItemVisualState {
    param(
        [System.Windows.Forms.ToolStripMenuItem]$Item,
        [AllowNull()][string]$ChipText
    )

    if (-not $Item) { return }

    $Item.AccessibleName = "__flyout_command__"
    $Item.AccessibleDescription = if ([string]::IsNullOrWhiteSpace($ChipText)) { "" } else { $ChipText.Trim().ToUpperInvariant() }
}

function Set-TrayGameGroupRowVisualState {
    param([System.Windows.Forms.ToolStripMenuItem]$Item)

    if (-not $Item) { return }
    $Item.AccessibleName = "__game_group_row__"
    $Item.AccessibleDescription = ""
    $Item.Padding = New-Object System.Windows.Forms.Padding(0)
}

function Get-TrayMenuWidthBudget {
    $widthBudget = [int]$script:TrayMenuPreferredWidth
    try {
        $screen = [System.Windows.Forms.Screen]::FromPoint([System.Windows.Forms.Cursor]::Position)
        if (-not $screen) { $screen = [System.Windows.Forms.Screen]::PrimaryScreen }
        if ($screen -and $screen.WorkingArea.Width -gt 0) {
            $screenBudget = [Math]::Max([int]$script:TrayMenuMinimumWidth, $screen.WorkingArea.Width - [int]$script:TrayMenuScreenMargin)
            $widthBudget = [Math]::Min($widthBudget, $screenBudget)
        }
    }
    catch {}
    return [Math]::Max([int]$script:TrayMenuMinimumWidth, $widthBudget)
}

function Set-TrayDropDownWidthBudget {
    param([System.Windows.Forms.ToolStripDropDown]$DropDown)

    if (-not $DropDown) { return }

    $widthBudget = Get-TrayMenuWidthBudget
    $DropDown.MaximumSize = New-Object System.Drawing.Size($widthBudget, 0)
    $DropDown.AutoSize = $true
}

function Set-TrayFlyoutWidth {
    # Runs each time a flyout opens, because labels and chips change.
    param([System.Windows.Forms.ToolStripDropDown]$DropDown)

    if (-not $DropDown -or -not ("DarkThemeRenderer" -as [type])) { return }
    [DarkThemeRenderer]::FitFlyout($DropDown, [int]$script:TrayMenuMinimumWidth, (Get-TrayMenuWidthBudget))
}

function Get-TraySubmenuDropDownDirection {
    <#
    .SYNOPSIS
    Picks the drop side for a root-level flyout against the root menu's own screen.

    .DESCRIPTION
    WinForms' default submenu direction math checks fit against the virtual
    desktop, so with a second monitor beside the tray a game-variant flyout
    that no longer fits next to the menu opens across the monitor seam
    instead of flipping to the other side (reproduced live 2026-07-22:
    root menu right edge at x=2552 on the primary, flyout at x=2560 on the
    secondary). Deciding against the working area of the screen that hosts
    the root menu restores the single-monitor flip behavior, so flyouts stay
    attached to the menu on the same display.
    #>
    param([System.Windows.Forms.ToolStripMenuItem]$Item)

    $default = [System.Windows.Forms.ToolStripDropDownDirection]::Default
    try {
        if (-not $Item -or -not $Item.Owner) { return $default }
        $owner = $Item.Owner
        if (-not $owner.Visible) { return $default }

        $ownerBounds = $owner.Bounds
        $screen = [System.Windows.Forms.Screen]::FromRectangle($ownerBounds)
        if (-not $screen) { return $default }
        $workArea = $screen.WorkingArea

        $dropWidth = 0
        $dropHeight = 0
        try {
            $preferred = $Item.DropDown.GetPreferredSize([System.Drawing.Size]::Empty)
            $dropWidth = [int]$preferred.Width
            $dropHeight = [int]$preferred.Height
        } catch {}
        $widthBudget = Get-TrayMenuWidthBudget
        if ($dropWidth -le 0 -or $dropWidth -gt $widthBudget) { $dropWidth = $widthBudget }

        if ([TileMenuStrip]::IsTile($Item)) {
            # A square's choices open under it, or over it when there is more
            # room above, so the pointer reaches them without crossing other
            # squares. They hang from the square's left edge unless that would
            # leave this screen; then from its right edge.
            $square = $owner.RectangleToScreen($Item.Bounds)
            $roomBelow = $workArea.Bottom - $square.Bottom
            $below = ($roomBelow -ge $dropHeight) -or ($roomBelow -ge ($square.Top - $workArea.Top))
            $rightward = ($square.Left + $dropWidth) -le $workArea.Right
            if ($below -and $rightward) { return [System.Windows.Forms.ToolStripDropDownDirection]::BelowRight }
            if ($below) { return [System.Windows.Forms.ToolStripDropDownDirection]::BelowLeft }
            if ($rightward) { return [System.Windows.Forms.ToolStripDropDownDirection]::AboveRight }
            return [System.Windows.Forms.ToolStripDropDownDirection]::AboveLeft
        }

        $seamMargin = 4
        $spaceRight = $workArea.Right - $ownerBounds.Right
        $spaceLeft = $ownerBounds.Left - $workArea.Left
        if ($spaceRight -ge ($dropWidth + $seamMargin)) {
            return [System.Windows.Forms.ToolStripDropDownDirection]::Right
        }
        if ($spaceLeft -ge ($dropWidth + $seamMargin)) {
            return [System.Windows.Forms.ToolStripDropDownDirection]::Left
        }
        # Neither side fits cleanly; take the roomier side instead of the seam.
        if ($spaceLeft -ge $spaceRight) {
            return [System.Windows.Forms.ToolStripDropDownDirection]::Left
        }
        return [System.Windows.Forms.ToolStripDropDownDirection]::Right
    } catch {
        Write-TrayLog "Flyout direction for '$($Item.Text)' fell back to the default: $($_.Exception.Message)" -Level "WARN"
        return $default
    }
}

function Invoke-TrayMenuPulseInvalidation {
    # One pulse frame: repaint the items the pulse changes, in the menu and in
    # any open flyout. The renderer decides which those are (IsPulsingItem).
    if (-not $script:notifyIcon -or -not ("DarkThemeRenderer" -as [type])) { return }
    [DarkThemeRenderer]::RepaintPulsingItems($script:notifyIcon.ContextMenuStrip)
}

function Stop-TrayMenuPulseTimer {
    if ($script:TrayMenuPulseTimer) {
        try { $script:TrayMenuPulseTimer.Stop() } catch {}
        try { $script:TrayMenuPulseTimer.Dispose() } catch {}
        $script:TrayMenuPulseTimer = $null
    }
    $script:TrayMenuPulseFrame = 0
    if ("DarkThemeRenderer" -as [type]) {
        try { [DarkThemeRenderer]::PulseFrame = 0 } catch {}
    }
}

function Start-TrayMenuPulseTimer {
    Stop-TrayMenuPulseTimer
    if (-not $script:notifyIcon -or -not $script:notifyIcon.ContextMenuStrip -or
        -not $script:notifyIcon.ContextMenuStrip.Visible) { return }
    $script:TrayMenuPulseTimer = New-Object System.Windows.Forms.Timer
    $script:TrayMenuPulseTimer.Interval = 90
    $script:TrayMenuPulseTimer.Add_Tick({
        try {
            if (-not $script:notifyIcon -or -not $script:notifyIcon.ContextMenuStrip -or
                -not $script:notifyIcon.ContextMenuStrip.Visible) {
                Stop-TrayMenuPulseTimer
                return
            }
            $script:TrayMenuPulseFrame = ($script:TrayMenuPulseFrame + 1) % 120
            if ("DarkThemeRenderer" -as [type]) {
                [DarkThemeRenderer]::PulseFrame = $script:TrayMenuPulseFrame
            }
            Invoke-TrayMenuPulseInvalidation
        } catch {
            Stop-TrayMenuPulseTimer
        }
    })
    $script:TrayMenuPulseTimer.Start()
}

function Set-IconState {
    <#
    .SYNOPSIS
    Sets the tray icon to a named state with appropriate visual.
    #>
    param(
        [ValidateSet("Idle", "Active", "Gaming", "Applying", "Warning", "Error")]
        [string]$State
    )

    $script:IconState = $State

    # Stop animation first to prevent timer tick racing
    if ($script:ApplyAnimTimer) {
        $script:ApplyAnimTimer.Stop()
    }
    $newIcon = New-StateIcon -State $State
    Set-IconSafe -NewIcon $newIcon
}

function Invoke-NotifyIconRefresh {
    <#
    .SYNOPSIS
    Re-registers the tray icon with Explorer to recover from shell startup races.
    #>
    param([string]$Reason = "runtime")

    if (-not $script:notifyIcon) { return }

    try {
        $state = if ($script:IconState) { $script:IconState } else { "Idle" }
        $freshIcon = New-StateIcon -State $state
        $script:notifyIcon.Visible = $false
        [System.Windows.Forms.Application]::DoEvents()
        Start-Sleep -Milliseconds 120
        Set-IconSafe -NewIcon $freshIcon
        $script:notifyIcon.Visible = $true
        Write-TrayLog "Notify icon refreshed ($Reason)"
    }
    catch {
        Write-TrayLog "Notify icon refresh failed ($Reason): $($_.Exception.Message)" -Level "WARN"
    }
}

function Start-StartupIconSelfHeal {
    <#
    .SYNOPSIS
    Performs a few delayed icon refreshes after startup.
    #>
    if ($script:StartupIconHealTimer) {
        try { $script:StartupIconHealTimer.Stop() } catch {}
        try { $script:StartupIconHealTimer.Dispose() } catch {}
    }

    $script:StartupIconHealAttempts = 0
    $script:StartupIconHealTimer = New-Object System.Windows.Forms.Timer
    $script:StartupIconHealTimer.Interval = 7000
    $script:StartupIconHealTimer.Add_Tick({
        try {
            $script:StartupIconHealAttempts++
            Invoke-NotifyIconRefresh -Reason "startup-heal-$($script:StartupIconHealAttempts)"
        }
        catch { try { Write-TrayLog "StartupIconHealTimer tick error: $($_.Exception.Message)" -Level "WARN" } catch {} }
        finally {
            if ($script:StartupIconHealAttempts -ge 3 -and $script:StartupIconHealTimer) {
                try { $script:StartupIconHealTimer.Stop() } catch {}
            }
        }
    })
    $script:StartupIconHealTimer.Start()
}

function Wait-ExplorerShellReady {
    <#
    .SYNOPSIS
    Waits briefly for explorer.exe in this session before registering NotifyIcon.
    #>
    param([int]$TimeoutSeconds = 45)

    try {
        $sessionId = (Get-Process -Id $PID -ErrorAction SilentlyContinue).SessionId
        $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
        while ((Get-Date) -lt $deadline) {
            $explorer = Get-Process -Name explorer -ErrorAction SilentlyContinue |
                Where-Object { $_.SessionId -eq $sessionId } |
                Select-Object -First 1
            if ($explorer) {
                return $true
            }
            Start-Sleep -Milliseconds 400
        }
    }
    catch {}

    return $false
}

function Play-ApplySuccessIconAnimation {
    <#
    .SYNOPSIS
    Plays the active theme's apply-success frame sequence, then stays on Active.
    #>
    $frames = $null
    $finalIcon = $null
    try {
        $frames = Get-ApplySuccessIcons
        if (-not $frames -or $frames.Count -lt 2) {
            Set-IconState -State "Active"
            return
        }

        $script:IconState = "Active"

        # Keep timings short so UX stays snappy.
        $durations = @(110, 120, 160)
        $maxStep = [Math]::Min($durations.Count, $frames.Count - 1)
        for ($i = 0; $i -lt $maxStep; $i++) {
            Set-IconSafe -NewIcon $frames[$i]
            [System.Windows.Forms.Application]::DoEvents()
            Start-Sleep -Milliseconds $durations[$i]
        }

        # Final frame is the steady active icon
        $finalIcon = $frames[$frames.Count - 1]
        Set-IconSafe -NewIcon $finalIcon
    }
    catch {
        Write-TrayLog "Play-ApplySuccessIconAnimation failed: $($_.Exception.Message)" -Level "WARN"
        Set-IconState -State "Active"
    }
    finally {
        if ($frames) {
            foreach ($frameIcon in @($frames)) {
                if ($frameIcon -and -not [object]::ReferenceEquals($frameIcon, $finalIcon) -and -not [object]::ReferenceEquals($frameIcon, $script:CurrentNotifyIcon)) {
                    try { $frameIcon.Dispose() } catch {}
                }
            }
        }
    }
}


# ============================================================================
# MENU STATE
# ============================================================================

$script:RecentMenuSectionMenu = $null
$script:RecentMenuSectionAnchor = $null
$script:RecentMenuSectionItems = @()
$script:RecentMenuSectionKey = $null

function Get-TrayRecentMenuProfileIds {
    <#
    .SYNOPSIS
    The profiles the menu's RECENT section shows, newest first: at most three,
    present in the catalog, and not already listed under FAVORITES.
    #>
    $favorites = @($script:TrayConfig.favorites)
    $ids = @()
    foreach ($entry in @($script:TrayConfig.recentProfiles)) {
        $id = "$($entry.id)"
        if (-not $id) { continue }
        if ($favorites -contains $id) { continue }
        if (-not $script:Profiles.Contains($id)) { continue }
        $ids += $id
        if ($ids.Count -ge 3) { break }
    }
    return $ids
}

# ============================================================================
# GAME LOGOS ON THE MENU'S SQUARES
# ============================================================================
# A square shows the game's own logo when there is one in the game-logos
# folder beside tray-config.json:
#   <game>.png      a picture the user put there; it always wins
#   <game>.exe.png  read from the installed game's executable (see
#                   Start-TrayGameLogoRefresh)
# <game> is the profile's game group id. Nothing is bundled with the tray and
# nothing is downloaded; a game with no file keeps the drawn mark.

$script:GameLogos = @{}
$script:GameMarks = @{}

function Get-TrayGameLogoPath {
    param([string]$GameGroup, [switch]$FromExecutable)

    $extension = if ($FromExecutable) { ".exe.png" } else { ".png" }
    $name = ($GameGroup -replace '[^A-Za-z0-9._-]', '_') + $extension
    return (Join-Path (Join-Path (Get-TrayConfigDir) "game-logos") $name)
}

function Get-TrayGameLogo {
    param([string]$GameGroup)

    if ([string]::IsNullOrWhiteSpace($GameGroup)) { return $null }
    if (-not $script:GameLogos.ContainsKey($GameGroup)) {
        $logo = $null
        foreach ($path in @((Get-TrayGameLogoPath -GameGroup $GameGroup), (Get-TrayGameLogoPath -GameGroup $GameGroup -FromExecutable))) {
            if (-not [System.IO.File]::Exists($path)) { continue }
            # The file may be anything the user saved there.
            try { $logo = [GameLogo]::Load($path); break }
            catch { Write-TrayLog "Game logo $path could not be read: $($_.Exception.Message)" -Level "WARN" }
        }
        $script:GameLogos[$GameGroup] = $logo
    }
    return $script:GameLogos[$GameGroup]
}

function Set-TrayMenuTileFace {
    # What a profile's or a game's square in the root menu shows. The variant
    # line is for a square that stands for one profile of a game that has
    # several (a recent or a favorite).
    param(
        [System.Windows.Forms.ToolStripMenuItem]$Item,
        [string]$ProfileId,
        [switch]$ShowVariant
    )

    $gameGroup = Get-GameGroup -ProfileId $ProfileId
    # A square has room for the game's name, not for a qualifier after a dash
    # or in brackets ("- G-SYNC HDR", "(Slippi)"); the banner and the flyout
    # header give the name in full.
    $title = (Get-GameGroupName -ProfileId $ProfileId) -replace '\s+-\s+.*$', '' -replace '\s*\([^)]*\)\s*$', ''
    $detail = if ($ShowVariant -and $script:Profiles[$ProfileId].Variant) { Get-ProfileVariantLabel -ProfileId $ProfileId } else { "" }
    $art = Get-TrayGameLogo -GameGroup $gameGroup
    if (-not $art) {
        # No logo on disk: the drawn mark, the same plain one for every square
        # of the game (a row's own image also carries sync and mode badges).
        if (-not $script:GameMarks.ContainsKey($gameGroup)) {
            $script:GameMarks[$gameGroup] = New-TrayGameGroupMedallionBitmap `
                -GameGroup $gameGroup `
                -Color ([System.Drawing.Color]::FromArgb(255, $Item.ForeColor)) `
                -Category "$($script:Profiles[$ProfileId].Cat)"
        }
        $art = $script:GameMarks[$gameGroup]
    }
    [DarkThemeRenderer]::SetTileFace($Item, $title, $detail, $gameGroup, $art)
}

function Stop-TrayGameLogoRefresh {
    if ($script:GameLogoTimer) {
        $script:GameLogoTimer.Stop()
        $script:GameLogoTimer.Dispose()
        $script:GameLogoTimer = $null
    }
    if ($script:GameLogoProc) {
        if (-not $script:GameLogoProc.HasExited) { $script:GameLogoProc.Kill() }
        $script:GameLogoProc.Dispose()
        $script:GameLogoProc = $null
    }
    if ($script:GameLogoOutputFile) {
        Remove-Item -LiteralPath $script:GameLogoOutputFile -Force -ErrorAction SilentlyContinue
        $script:GameLogoOutputFile = $null
    }
    $script:GameLogoTask = $null
}

function Complete-TrayGameLogoRefreshIfReady {
    try {
        # DoEvents during apply/restore can dispatch this timer.
        if ($script:MutatingOperationInProgress) { return }

        # First tick: ask the backend which games are installed. The command
        # only reads (launcher manifests, the registry, folder listings).
        if (-not $script:GameLogoProc) {
            $script:GameLogoOutputFile = [System.IO.Path]::GetTempFileName()
            $script:GameLogoStartedAt = [DateTime]::UtcNow
            $script:GameLogoProc = Start-Process -FilePath $script:PythonExe `
                -ArgumentList (Get-AbsoBackendArgs -CommandArgs @("games", "--json")) `
                -NoNewWindow -PassThru -WorkingDirectory $script:ProjectRoot `
                -RedirectStandardOutput $script:GameLogoOutputFile
            if (-not $script:GameLogoProc) { throw "games command did not start" }
            # PS 5.1 requires caching the handle to retain the exit code after exit.
            $null = $script:GameLogoProc.Handle
            $script:GameLogoTimer.Interval = 500
            return
        }
        if (([DateTime]::UtcNow - $script:GameLogoStartedAt).TotalSeconds -ge 120) { throw "timed out after 120s" }

        # Backend done: hand each installed game that a profile covers to the
        # worker thread, which finds the executable and reads its icon.
        if (-not $script:GameLogoTask) {
            if (-not $script:GameLogoProc.HasExited) { return }
            $payload = Get-Content -LiteralPath $script:GameLogoOutputFile -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
            if (-not $payload.success) { throw "games command failed" }
            $script:GameLogoGroupByFile = @{}
            $entries = foreach ($game in @($payload.data.games)) {
                foreach ($profileId in $script:Profiles.Keys) {
                    if (@($script:Profiles[$profileId].Exes) -notcontains "$($game.executable)") { continue }
                    $gameGroup = Get-GameGroup -ProfileId $profileId
                    $file = Get-TrayGameLogoPath -GameGroup $gameGroup -FromExecutable
                    if ($script:GameLogoGroupByFile.ContainsKey($file)) { continue }
                    $script:GameLogoGroupByFile[$file] = $gameGroup
                    "$($game.install_path)|$($game.executable)|$file"
                }
            }
            # Every other game with a profile (one the backend has no detection
            # rule for, such as a user's own profile) is looked for among the
            # desktop and Start menu shortcuts, by executable or by name.
            $wantedGroups = [ordered]@{}
            foreach ($profileId in $script:Profiles.Keys) {
                $gameGroup = Get-GameGroup -ProfileId $profileId
                if ([string]::IsNullOrWhiteSpace($gameGroup)) { continue }
                $file = Get-TrayGameLogoPath -GameGroup $gameGroup -FromExecutable
                if ($script:GameLogoGroupByFile.ContainsKey($file)) { continue }
                if (-not $wantedGroups.Contains($file)) {
                    $wantedGroups[$file] = @{ Group = $gameGroup; Exes = @(); Names = @($gameGroup) }
                }
                $profile = $script:Profiles[$profileId]
                $wantedGroups[$file].Exes += @($profile.Exes | Where-Object { $_ })
                foreach ($name in @($profile.GroupName, ("$($profile.Name)" -replace '(:|\s+-\s+|\s*\().*$', ''))) {
                    if (-not [string]::IsNullOrWhiteSpace("$name")) { $wantedGroups[$file].Names += "$name" }
                }
            }
            $wants = foreach ($file in $wantedGroups.Keys) {
                $want = $wantedGroups[$file]
                if ($want.Exes.Count -eq 0 -and $want.Names.Count -eq 0) { continue }
                $script:GameLogoGroupByFile[$file] = $want.Group
                "$((@($want.Exes) | Select-Object -Unique) -join ';')|$((@($want.Names) | Select-Object -Unique) -join ';')|$file"
            }
            $shortcutFolders = @(
                [Environment]::GetFolderPath("Desktop"),
                [Environment]::GetFolderPath("CommonDesktopDirectory"),
                [Environment]::GetFolderPath("Programs"),
                [Environment]::GetFolderPath("CommonPrograms")
            )
            [void][System.IO.Directory]::CreateDirectory((Join-Path (Get-TrayConfigDir) "game-logos"))
            $script:GameLogoInstalledCount = @($entries).Count
            $script:GameLogoShortcutCount = @($wants).Count
            $script:GameLogoTask = [GameLogo]::SaveAllAsync([string[]]@($entries), [string[]]$shortcutFolders, [string[]]@($wants))
            return
        }

        if (-not $script:GameLogoTask.IsCompleted) { return }
        if ($script:GameLogoTask.IsFaulted) { throw $script:GameLogoTask.Exception.InnerException }
        $written = @($script:GameLogoTask.Result)
        foreach ($file in $written) {
            $gameGroup = $script:GameLogoGroupByFile[$file]
            $oldLogo = $script:GameLogos[$gameGroup]
            $script:GameLogos.Remove($gameGroup)
            [DarkThemeRenderer]::SetGameArt($script:notifyIcon.ContextMenuStrip, $gameGroup, (Get-TrayGameLogo -GameGroup $gameGroup))
            if ($oldLogo) { $oldLogo.Dispose() }
        }
        Write-TrayLog "Game logos: $($script:GameLogoInstalledCount) installed games matched, $($script:GameLogoShortcutCount) others looked for among shortcuts, $($written.Count) logo files written"
        Stop-TrayGameLogoRefresh
    }
    catch {
        Write-TrayLog "Game logo refresh failed: $($_.Exception.Message)" -Level "WARN"
        Stop-TrayGameLogoRefresh
    }
}

function Start-TrayGameLogoRefresh {
    <#
    .SYNOPSIS
    Once per tray start, read the logos of the installed games out of their
    executables into the game-logos folder, and put new ones on the menu.

    .DESCRIPTION
    Runs after startup has settled, as a backend child process followed by a
    worker thread, with a timer polling for each to finish; nothing waits on
    the UI thread. A logo is read again only when the game's executable is
    newer than the file from last time.
    #>
    if (-not $script:PythonExe -or $script:GameLogoTimer) { return }
    $script:GameLogoTimer = New-Object System.Windows.Forms.Timer
    $script:GameLogoTimer.Interval = 10000
    $script:GameLogoTimer.Add_Tick({ Complete-TrayGameLogoRefreshIfReady })
    $script:GameLogoTimer.Start()
}

function Update-TrayRecentMenuSection {
    <#
    .SYNOPSIS
    Rebuilds the menu's RECENT section when the recent list or the active
    profile has changed since it was last drawn.

    .DESCRIPTION
    The section used to be built once at startup, so a profile applied later
    did not appear under RECENT until the tray restarted.
    #>
    $menu = $script:RecentMenuSectionMenu
    $anchor = $script:RecentMenuSectionAnchor
    if (-not $menu -or -not $anchor) { return }

    $recentIds = @(Get-TrayRecentMenuProfileIds)
    $sectionKey = ($recentIds -join "|") + "#$script:activeProfile"
    if ($sectionKey -eq $script:RecentMenuSectionKey) { return }

    $menu.SuspendLayout()
    try {
        foreach ($oldItem in $script:RecentMenuSectionItems) {
            $menu.Items.Remove($oldItem)
            Set-MenuItemImageSafe -Item $oldItem -NewImage $null
            $oldItem.Dispose()
        }
        $script:RecentMenuSectionItems = @()

        if ($recentIds.Count -gt 0) {
            $gameGroupKeys = @{}
            foreach ($rId in $recentIds) {
                $recentGroup = Get-GameGroup -ProfileId $rId
                if ([string]::IsNullOrWhiteSpace($recentGroup)) { continue }
                $gameGroupKeys["$recentGroup".Trim().ToLowerInvariant()] = $true
            }

            $recentLabel = New-Object System.Windows.Forms.ToolStripMenuItem
            $recentLabel.Text = "RECENT"
            $recentLabel.Enabled = $false
            $recentLabel.BackColor = $script:Colors.Background
            $recentLabel.ForeColor = Get-TraySectionHeaderTint -Section "Recent"
            $recentLabel.Font = $script:FontSectionHeader
            Set-TraySectionHeaderVisualState `
                -Item $recentLabel `
                -ChipText (Get-TraySectionHeaderSummaryChips `
                    -ItemCount $recentIds.Count `
                    -ItemSingular "recent" `
                    -ItemPlural "recent" `
                    -GameCount $gameGroupKeys.Count)
            $recentLabel.Image = $null
            $newItems = @($recentLabel)

            foreach ($rId in $recentIds) {
                $p = $script:Profiles[$rId]
                $item = New-Object System.Windows.Forms.ToolStripMenuItem
                $item.Text = Get-TrayProfileObjectDisplayName -Profile $p -Fallback $rId
                $item.Tag = $rId
                $item.Image = New-TrayProfileMenuImage `
                    -ProfileId $rId `
                    -IsActive ($rId -eq $script:activeProfile) `
                    -ShowSyncBadge $true
                $item.BackColor = $script:Colors.Background
                $item.ForeColor = Dim-Color -Color (Get-TrayProfileMenuAccent -ProfileId $rId -Profile $p) -Alpha 210
                $item.Font = $script:FontMenuRow
                Set-TrayProfileMenuItemMetadata -Item $item -ProfileId $rId -Profile $p -ExtraChipText "RECENT"
                $item.Checked = ($rId -eq $script:activeProfile)
                Set-TrayMenuTileFace -Item $item -ProfileId $rId -ShowVariant
                $item.Add_Click({
                    param($s, $ev)
                    Apply-Profile $s.Tag
                }.GetNewClosure())
                Register-TrayProfileHoverPreview -Item $item -ProfileId $rId
                $newItems += $item
            }

            $insertAt = $menu.Items.IndexOf($anchor)
            foreach ($newItem in $newItems) {
                $menu.Items.Insert($insertAt, $newItem)
                $insertAt++
            }
            $script:RecentMenuSectionItems = $newItems
        }
        $script:RecentMenuSectionKey = $sectionKey
    }
    finally {
        $menu.ResumeLayout()
    }
}

function Update-MenuState {
    $fullRefresh = -not $script:MenuStateInitialized
    $previousRenderedActive = $script:LastRenderedActiveProfile

    foreach ($item in $script:profileMenuItems) {
        $isActive = ($item.Tag -eq $script:activeProfile)
        $wasActive = ($item.Tag -eq $previousRenderedActive)
        $needsVisualRefresh = $fullRefresh -or $isActive -or $wasActive
        $item.Checked = $isActive

        $p = $script:Profiles[$item.Tag]
        if (-not $p) { continue }
        $catColor = Get-CategoryColor -Category $p.Cat -Fallback $script:Colors.Text
        $gameColor = Get-TrayProfileAccentColor -ProfileId $item.Tag -Profile $p -Fallback $catColor

        # Items inside submenus (OwnerItem is a ToolStripMenuItem) vs top-level items
        $inSubmenu = ($null -ne $item.OwnerItem -and $item.OwnerItem -is [System.Windows.Forms.ToolStripMenuItem])

        if (-not $needsVisualRefresh) { continue }

        try {
            $item.Text = Get-ProfileMenuDisplayText -ProfileId $item.Tag -InSubmenu $inSubmenu
            Set-TrayProfileMenuItemMetadata -Item $item -ProfileId $item.Tag -Profile $p
            $showSyncBadge = ($item.AccessibleName -eq "__profile_menu_item__")
            $favoriteBadge = (Test-Favorite -ProfileId $item.Tag -Config $script:TrayConfig)
            if ($isActive) {
                $newImage = New-TrayProfileMenuImage `
                    -ProfileId $item.Tag `
                    -IsActive $true `
                    -InSubmenu $inSubmenu `
                    -ShowSyncBadge $showSyncBadge `
                    -FavoriteBadge $favoriteBadge
                Set-MenuItemImageSafe -Item $item -NewImage $newImage
                $item.ForeColor = [System.Drawing.Color]::FromArgb(
                    255,
                    [Math]::Min(255, $gameColor.R + 30),
                    [Math]::Min(255, $gameColor.G + 30),
                    [Math]::Min(255, $gameColor.B + 30)
                )
                # Bold is reserved for exactly one thing: the active profile.
                $item.Font = $script:FontMenuRowBold
                $item.BackColor = Blend-Color -Base $script:Colors.Background -Overlay $gameColor -Ratio 0.15
            }
            else {
                $newImage = New-TrayProfileMenuImage `
                    -ProfileId $item.Tag `
                    -IsActive $false `
                    -InSubmenu $inSubmenu `
                    -ShowSyncBadge $showSyncBadge `
                    -FavoriteBadge $favoriteBadge
                Set-MenuItemImageSafe -Item $item -NewImage $newImage
                $item.ForeColor = $gameColor
                $item.Font = $script:FontMenuRow
                $item.BackColor = $script:Colors.Background
            }
        }
        catch {
            Write-TrayLog "Update-MenuState icon error for $($item.Tag): $($_.Exception.Message)" -Level "ERROR"
        }
    }
    # RECENT rows are not in $script:profileMenuItems: the section is rebuilt as
    # a block. A failure there must not stop the rest of this update, which
    # runs at the end of every profile apply.
    try { Update-TrayRecentMenuSection }
    catch { Write-TrayLog "Recent menu section update failed: $($_.Exception.Message)" -Level "ERROR" }

    if ($script:restoreItem) { $script:restoreItem.Enabled = ($null -ne $script:activeProfile) }
    if ($script:applyPendingItem) {
        $pendingApplyTextForAction = Get-ActiveProfilePendingApplyText
        $pendingFixCheckingText = Get-ActiveProfileVerificationInProgressText
        $pendingFixChecking = (
            $null -ne $script:activeProfile -and
            -not [string]::IsNullOrWhiteSpace($pendingFixCheckingText)
        )
        $script:applyPendingItem.Enabled = (
            $null -ne $script:activeProfile -and
            -not [string]::IsNullOrWhiteSpace($pendingApplyTextForAction)
        )
        $script:applyPendingItem.Visible = ($script:applyPendingItem.Enabled -or $pendingFixChecking)
        if ($script:applyPendingItem.Enabled) {
            if ($script:ActiveProfileVerificationStatus -eq "mismatch") {
                $script:applyPendingItem.Text = "Reapply Active Profile: $pendingApplyTextForAction"
                $script:applyPendingItem.ToolTipText = "Verifier mismatch: $pendingApplyTextForAction. Reapply the active profile to write the current target settings."
                $script:applyPendingItem.AccessibleDescription = "PROFILE MISMATCH"
            }
            else {
                $script:applyPendingItem.Text = "Apply Pending Fixes: $pendingApplyTextForAction"
                $script:applyPendingItem.ToolTipText = "Targeted verifier fix: $pendingApplyTextForAction. No backup, baseline restore, or display reset."
                $script:applyPendingItem.AccessibleDescription = "PENDING FIXES"
            }
            Set-MenuItemImageSafe -Item $script:applyPendingItem -NewImage (New-ActionBitmap -Action "PendingFix" -Color $script:Colors.AccentAmber)
        }
        elseif ($pendingFixChecking) {
            $script:applyPendingItem.Text = "Checking Pending Fixes"
            $script:applyPendingItem.ToolTipText = "Verifier is reading current settings; pending fixes will appear here if found."
            $script:applyPendingItem.AccessibleDescription = "CHECKING PENDING FIXES"
            Set-MenuItemImageSafe -Item $script:applyPendingItem -NewImage (New-ActionBitmap -Action "PendingFix" -Color $script:Colors.AccentBlue)
        }
        else {
            $script:applyPendingItem.Text = "Apply Pending Fixes"
            $script:applyPendingItem.ToolTipText = "No verifier-reported pending fixes for the active profile"
            $script:applyPendingItem.AccessibleDescription = "NO PENDING FIXES"
            Set-MenuItemImageSafe -Item $script:applyPendingItem -NewImage (New-ActionBitmap -Action "PendingFix" -Color $script:Colors.TextDisabled)
        }
    }

    Restore-TrayTooltipFromState
    Set-TrayActiveStatusItemFromState

    # Update status bar
    if ($script:statusBarItem) {
        $statusParts = [System.Collections.Generic.List[string]]::new()
        $pendingApplyText = Get-ActiveProfilePendingApplyText
        $rebootPendingText = Get-ActiveProfileRebootPendingText
        $verificationProgressText = Get-ActiveProfileVerificationInProgressText
        $statusIsVerificationMismatch = ($script:ActiveProfileVerificationStatus -eq "mismatch")
        if ($pendingApplyText) {
            $pendingStatusLabel = if ($statusIsVerificationMismatch) { "Profile mismatch" } else { "Pending profile fix" }
            Add-UniqueTrayMessage -Target $statusParts -Message "${pendingStatusLabel}: $pendingApplyText"
        }
        if ($rebootPendingText) { Add-UniqueTrayMessage -Target $statusParts -Message "Windows restart required: $rebootPendingText" }
        if ($verificationProgressText) { Add-UniqueTrayMessage -Target $statusParts -Message "Checking profile state" }
        $manualStepText = Get-ActiveProfileManualStepText
        if ($manualStepText) { Add-UniqueTrayMessage -Target $statusParts -Message $manualStepText }
        $lastActionText = Normalize-TrayLastActionMessage -Message $script:LastAction
        $statusBarLastActionText = $lastActionText
        if (
            $statusIsVerificationMismatch -and
            -not [string]::IsNullOrWhiteSpace($statusBarLastActionText) -and
            $statusBarLastActionText.StartsWith("Profile mismatch:")
        ) {
            $statusBarLastActionText = $null
        }
        if ($statusBarLastActionText) { Add-UniqueTrayMessage -Target $statusParts -Message $statusBarLastActionText }
        $lastActionTimeMessage = Get-TrayLastActionTimeMessage -Value $script:LastActionTime
        $statusShouldShowActionTime = (
            $lastActionTimeMessage -and
            [string]::IsNullOrWhiteSpace($pendingApplyText) -and
            [string]::IsNullOrWhiteSpace($rebootPendingText) -and
            [string]::IsNullOrWhiteSpace($verificationProgressText) -and
            $statusParts.Count -lt 2
        )
        if ($statusShouldShowActionTime) { Add-UniqueTrayMessage -Target $statusParts -Message $lastActionTimeMessage }
        $backupTime = Get-LastBackupTime
        $statusHasBackup = ($backupTime -ne "Never")
        if ($statusHasBackup -and $statusParts.Count -lt 2) { Add-UniqueTrayMessage -Target $statusParts -Message "Backup: $backupTime" }
        $statusBarText = if ($statusParts.Count -gt 0) { @($statusParts) -join '  |  ' } else { "Ready" }
        $script:statusBarItem.Text = "  $statusBarText"
        $script:statusBarItem.ForeColor = [System.Drawing.Color]::FromArgb(255, 95, 127, 127)
        $script:statusBarItem.AccessibleDescription = Get-TrayStatusBarChipText `
            -PendingApplyText $pendingApplyText `
            -RebootPendingText $rebootPendingText `
            -VerificationProgressText $verificationProgressText `
            -LastActionText $statusBarLastActionText `
            -HasBackup $statusHasBackup
        $statusImage = New-TrayStatusBarImage `
            -PendingApplyText $pendingApplyText `
            -RebootPendingText $rebootPendingText `
            -VerificationProgressText $verificationProgressText `
            -ProfileId $script:activeProfile `
            -LastActionText $statusBarLastActionText `
            -FallbackColor $script:statusBarItem.ForeColor
        Set-MenuItemImageSafe -Item $script:statusBarItem -NewImage $statusImage
    }

    $script:LastRenderedActiveProfile = $script:activeProfile
    $script:MenuStateInitialized = $true
}

# ============================================================================
# SYSTEM INFO
# ============================================================================

function Ensure-TrayDisplaySettingsReader {
    if ("Abso.Tray.DisplaySettingsReader" -as [type]) { return $true }
    if ($script:TrayDisplaySettingsReaderUnavailable) { return $false }

    try {
        Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;

namespace Abso.Tray {
    public static class DisplaySettingsReader {
        private const int ENUM_CURRENT_SETTINGS = -1;

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Ansi)]
        public struct DEVMODE {
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmDeviceName;
            public short dmSpecVersion;
            public short dmDriverVersion;
            public short dmSize;
            public short dmDriverExtra;
            public int dmFields;
            public int dmPositionX;
            public int dmPositionY;
            public int dmDisplayOrientation;
            public int dmDisplayFixedOutput;
            public short dmColor;
            public short dmDuplex;
            public short dmYResolution;
            public short dmTTOption;
            public short dmCollate;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmFormName;
            public short dmLogPixels;
            public int dmBitsPerPel;
            public int dmPelsWidth;
            public int dmPelsHeight;
            public int dmDisplayFlags;
            public int dmDisplayFrequency;
            public int dmICMMethod;
            public int dmICMIntent;
            public int dmMediaType;
            public int dmDitherType;
            public int dmReserved1;
            public int dmReserved2;
            public int dmPanningWidth;
            public int dmPanningHeight;
        }

        [DllImport("user32.dll", CharSet = CharSet.Ansi)]
        private static extern bool EnumDisplaySettings(string deviceName, int modeNum, ref DEVMODE devMode);

        public static int GetCurrentRefreshRate(string deviceName) {
            DEVMODE mode = new DEVMODE();
            mode.dmSize = (short)Marshal.SizeOf(typeof(DEVMODE));
            return EnumDisplaySettings(deviceName, ENUM_CURRENT_SETTINGS, ref mode) ? mode.dmDisplayFrequency : 0;
        }
    }
}
"@ -ErrorAction Stop
        return $true
    }
    catch {
        $script:TrayDisplaySettingsReaderUnavailable = $true
        if (-not $script:TrayDisplaySettingsReaderWarned) {
            Write-TrayLog "Failed to load display settings reader: $($_.Exception.Message)" -Level "WARN"
            $script:TrayDisplaySettingsReaderWarned = $true
        }
        return $false
    }
}

function ConvertTo-TrayRefreshRate {
    param([AllowNull()][object]$Rate)

    if ($null -eq $Rate -or [string]::IsNullOrWhiteSpace("$Rate")) { return $null }

    try {
        $numeric = [double]::Parse("$Rate", [System.Globalization.CultureInfo]::InvariantCulture)
    }
    catch {
        return $null
    }

    if ($numeric -le 1) { return $null }

    $commonRates = @(24, 30, 48, 50, 60, 72, 75, 90, 100, 120, 144, 165, 170, 175, 180, 200, 240, 280, 300, 360, 480)
    foreach ($commonRate in $commonRates) {
        if ([Math]::Abs($numeric - $commonRate) -le 1.0) { return [int]$commonRate }
    }

    return [int][Math]::Round($numeric, 0)
}

function Format-TrayRefreshRate {
    param([AllowNull()][object]$Rate)

    $normalized = ConvertTo-TrayRefreshRate -Rate $Rate
    if ($null -eq $normalized) { return $null }
    return "{0}Hz" -f $normalized
}

function Get-TrayScreenRefreshSnapshot {
    param([AllowNull()][object[]]$Screens)

    if (-not $Screens) {
        try {
            $Screens = @([System.Windows.Forms.Screen]::AllScreens)
        }
        catch {
            Write-TrayLog "Failed to enumerate screens: $($_.Exception.Message)" -Level "WARN"
            return @()
        }
    }

    $apiReady = Ensure-TrayDisplaySettingsReader
    $snapshot = @()
    foreach ($screen in @($Screens)) {
        $rate = $null
        if ($apiReady -and $screen -and -not [string]::IsNullOrWhiteSpace("$($screen.DeviceName)")) {
            try {
                $rate = [Abso.Tray.DisplaySettingsReader]::GetCurrentRefreshRate("$($screen.DeviceName)")
            }
            catch {
                if (-not $script:TrayDisplaySettingsReaderWarned) {
                    Write-TrayLog "Failed to read display refresh for $($screen.DeviceName): $($_.Exception.Message)" -Level "WARN"
                    $script:TrayDisplaySettingsReaderWarned = $true
                }
            }
        }

        $normalizedRate = ConvertTo-TrayRefreshRate -Rate $rate
        $snapshot += [pscustomobject]@{
            DeviceName = if ($screen) { "$($screen.DeviceName)" } else { "" }
            Primary = if ($screen) { [bool]$screen.Primary } else { $false }
            RefreshRate = $normalizedRate
            RefreshText = if ($null -ne $normalizedRate) { "{0}Hz" -f $normalizedRate } else { $null }
        }
    }

    return @($snapshot)
}

function Get-TrayDisplaySummary {
    param([AllowNull()][object]$FallbackRefreshRate)

    $fallbackText = Format-TrayRefreshRate -Rate $FallbackRefreshRate
    try {
        $screens = @([System.Windows.Forms.Screen]::AllScreens)
    }
    catch {
        if ($fallbackText) { return $fallbackText }
        return "Display status not reported"
    }

    $screenCount = @($screens).Count
    if ($screenCount -le 0) {
        if ($fallbackText) { return $fallbackText }
        return "Display status not reported"
    }

    $refreshRecords = Get-TrayScreenRefreshSnapshot -Screens $screens
    $rateLabels = @(
        $refreshRecords |
            Where-Object { $null -ne $_.RefreshRate -and -not [string]::IsNullOrWhiteSpace("$($_.RefreshText)") } |
            Sort-Object RefreshRate -Descending |
            Select-Object -ExpandProperty RefreshText -Unique
    )

    if ($screenCount -gt 1) {
        if ($rateLabels.Count -gt 1) {
            return "$screenCount displays - $($rateLabels -join '/') mixed"
        }
        if ($rateLabels.Count -eq 1) {
            return "$screenCount displays - $($rateLabels[0])"
        }
        if ($fallbackText) {
            return "$screenCount displays - adapter $fallbackText"
        }
        return "$screenCount displays"
    }

    if ($rateLabels.Count -ge 1) { return "$($rateLabels[0])" }
    if ($fallbackText) { return $fallbackText }
    return "Display status not reported"
}

function Get-SystemInfo {
    $info = @{
        GPU = "GPU not reported"
        Monitor = "Display not reported"
        RefreshRate = "Refresh rate not reported"
        DisplaySummary = "Display status not reported"
    }

    try {
        $virtualAdapters = @(
            "Parsec", "Virtual", "Microsoft Basic", "Microsoft Remote",
            "VNC", "TeamViewer", "AnyDesk", "Citrix", "VMware", "VirtualBox", "Hyper-V"
        )

        $gpus = Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue
        $realGpu = $gpus | Where-Object {
            $name = $_.Name
            $isVirtual = $false
            foreach ($v in $virtualAdapters) {
                if ($name -like "*$v*") { $isVirtual = $true; break }
            }
            -not $isVirtual
        } | Select-Object -First 1

        if (-not $realGpu) { $realGpu = $gpus | Select-Object -First 1 }

        if ($realGpu) {
            $gpuName = $realGpu.Name -replace "NVIDIA ", "" -replace "GeForce ", "" -replace "AMD ", "" -replace "Radeon ", ""
            $info.GPU = $gpuName.Trim()
        }

        $monitor = Get-CimInstance WmiMonitorID -Namespace root/wmi -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($monitor -and $monitor.UserFriendlyName) {
            $name = [System.Text.Encoding]::ASCII.GetString($monitor.UserFriendlyName).Trim([char]0)
            $info.Monitor = $name
        }

        $fallbackRefreshRate = $null
        if ($realGpu -and $realGpu.CurrentRefreshRate) {
            $fallbackRefreshRate = $realGpu.CurrentRefreshRate
            $info.RefreshRate = Format-TrayRefreshRate -Rate $fallbackRefreshRate
        }

        $info.DisplaySummary = Get-TrayDisplaySummary -FallbackRefreshRate $fallbackRefreshRate
    }
    catch {
        Write-TrayLog "Failed to get system info: $($_.Exception.Message)" -Level "WARN"
    }

    return $info
}

function ConvertTo-TrayDateTime {
    param([AllowNull()][object]$Value)

    if ($null -eq $Value -or [string]::IsNullOrWhiteSpace("$Value")) {
        return $null
    }

    if ($Value -is [DateTime]) {
        return [DateTime]$Value
    }

    try {
        return [DateTime]::Parse("$Value", [System.Globalization.CultureInfo]::InvariantCulture)
    }
    catch {
        return $null
    }
}

function Format-TrayTimestamp {
    param([AllowNull()][object]$Value)

    $dt = ConvertTo-TrayDateTime -Value $Value
    if (-not $dt) { return "time unknown" }

    if ($dt.Year -eq (Get-Date).Year) {
        return $dt.ToString("MMM d HH:mm", [System.Globalization.CultureInfo]::InvariantCulture)
    }
    return $dt.ToString("yyyy MMM d HH:mm", [System.Globalization.CultureInfo]::InvariantCulture)
}

function Set-TrayLastAction {
    param([AllowNull()][string]$Message)

    if ([string]::IsNullOrWhiteSpace($Message)) {
        $script:LastAction = $null
        $script:LastActionTime = $null
        return
    }

    $script:LastAction = Normalize-TrayLastActionMessage -Message $Message
    $script:LastActionTime = Get-Date
}

function Normalize-TrayLastActionMessage {
    param([AllowNull()][string]$Message)

    if ([string]::IsNullOrWhiteSpace($Message)) { return $null }

    $text = "$Message".Trim()
    if ($text -match '(?i)^Restart required:\s*(.+)$') {
        return "Windows restart required: $($Matches[1].Trim())"
    }
    if ($text -match '(?i)^Restart required$') {
        return "Windows restart required"
    }
    if ($text -match '(?i)^Needs apply:\s*(.+)$') {
        return "Pending profile fix: $($Matches[1].Trim())"
    }
    if ($text -match '(?i)^Needs apply$') {
        return "Pending profile fix"
    }
    return $text
}

function Get-TrayLastActionTimeMessage {
    param([AllowNull()][object]$Value)

    $displayTime = Format-TrayTimestamp -Value $Value
    if ($displayTime -eq "time unknown") { return $null }
    return "Action: $displayTime"
}

function Get-TrayStatusBarChipText {
    param(
        [AllowNull()][string]$PendingApplyText,
        [AllowNull()][string]$RebootPendingText,
        [AllowNull()][string]$VerificationProgressText,
        [AllowNull()][string]$LastActionText,
        [bool]$HasBackup = $false,
        [bool]$Preview = $false
    )

    $chips = [System.Collections.Generic.List[string]]::new()
    if ($Preview) { [void]$chips.Add("PREVIEW") }
    if (-not [string]::IsNullOrWhiteSpace($PendingApplyText)) { [void]$chips.Add("FIX") }
    if (-not [string]::IsNullOrWhiteSpace($RebootPendingText)) { [void]$chips.Add("RESTART") }
    if (-not [string]::IsNullOrWhiteSpace($VerificationProgressText)) { [void]$chips.Add("CHECK") }
    if (-not [string]::IsNullOrWhiteSpace($LastActionText)) { [void]$chips.Add("ACTION") }
    if ($HasBackup) { [void]$chips.Add("BACKUP") }
    if ($chips.Count -eq 0) { [void]$chips.Add("READY") }
    return (@($chips) -join "|")
}

function New-TrayLastActionStatusBitmap {
    param(
        [AllowNull()][string]$LastActionText,
        [AllowNull()][System.Drawing.Color]$FallbackColor
    )

    if ([string]::IsNullOrWhiteSpace($LastActionText)) { return $null }

    $text = Normalize-TrayLastActionMessage -Message $LastActionText
    $dimColor = if ($FallbackColor) { $FallbackColor } else { $script:Colors.TextDim }
    $action = $null
    $color = $dimColor

    switch -Regex ($text) {
        '^(Pending profile fix|Profile mismatch|No active profile to repair|No pending profile fixes|No pending profile fix|Pending profile fixes|Fixed:)' {
            $action = "PendingFix"; $color = $script:Colors.AccentAmber; break
        }
        '^(Windows restart required)' {
            $action = "WindowsRestart"; $color = $script:Colors.AccentAmber; break
        }
        '^(Restored|Restore|Restore hotkey)' {
            $action = "Restore"; $color = $script:Colors.AccentPurple; break
        }
        '^(Audit|Verify|Verification)' {
            $action = "Audit"; $color = $script:Colors.AccentBlue; break
        }
        '^(Startup)' {
            $action = "Startup"
            $color = if ($text -match '(?i)failed|warning') { $script:Colors.AccentAmber } else { $script:Colors.AccentBlue }
            break
        }
        '^(Display reset)' {
            $action = "Reset"; $color = $script:Colors.AccentAmber; break
        }
        '^(Standby|Clearing standby)' {
            $action = "Memory"; $color = $script:Colors.AccentBlue; break
        }
        '^(Quick Panel)' {
            $action = "QuickPanel"; $color = $script:Colors.AccentGreen; break
        }
        '^(Profiles refreshed|Profiles fallback|Profile refresh)' {
            $action = "Refresh"; $color = $script:Colors.AccentBlue; break
        }
        '^(Tray restart)' {
            $action = "Refresh"
            $color = if ($text -match '(?i)failed|warning') { $script:Colors.AccentAmber } else { $script:Colors.AccentBlue }
            break
        }
        '^(Opened backups|Open backups|No backups|Current backups)' {
            $action = "Backups"; $color = $script:Colors.AccentPurple; break
        }
        '^(Opened tray log|Open tray log)' {
            $action = "Log"; $color = $dimColor; break
        }
        '^(Opened tray settings|Open tray settings|Tray settings)' {
            $action = "Settings"; $color = $script:Colors.Text; break
        }
        '^(Opened installed runtime folder|Open runtime folder|Opened user profiles folder|Open profiles folder)' {
            $action = "Folder"; $color = $dimColor; break
        }
        '^(Toast popups)' {
            $action = "Toast"; $color = $script:Colors.AccentBlue; break
        }
        '^(Tray audio cues)' {
            $action = "Sound"; $color = $script:Colors.AccentBlue; break
        }
        '^(Profile missing|Profile not found|Apply timed out|Apply failed:|Not applied\.|Applied|Failed:|Error:)' {
            $action = "Apply"; $color = $script:Colors.AccentAmber; break
        }
        default {
            $action = $null
        }
    }

    if ([string]::IsNullOrWhiteSpace($action)) { return $null }
    return New-ActionBitmap -Action $action -Color $color
}

function New-TrayStatusBarImage {
    param(
        [AllowNull()][string]$PendingApplyText,
        [AllowNull()][string]$RebootPendingText,
        [AllowNull()][string]$VerificationProgressText,
        [AllowNull()][string]$ProfileId,
        [AllowNull()][string]$LastActionText,
        [AllowNull()][System.Drawing.Color]$FallbackColor
    )

    $dimColor = if ($FallbackColor) { $FallbackColor } else { $script:Colors.TextDim }
    if (-not [string]::IsNullOrWhiteSpace($PendingApplyText)) {
        return New-ActionBitmap -Action "PendingFix" -Color $script:Colors.AccentAmber
    }
    if (-not [string]::IsNullOrWhiteSpace($RebootPendingText)) {
        return New-ActionBitmap -Action "WindowsRestart" -Color $script:Colors.AccentAmber
    }
    $verificationBadge = -not [string]::IsNullOrWhiteSpace($VerificationProgressText)
    if (
        -not [string]::IsNullOrWhiteSpace($ProfileId) -and
        $script:Profiles -and
        $script:Profiles.Contains($ProfileId)
    ) {
        $favoriteBadge = (Test-Favorite -ProfileId $ProfileId -Config $script:TrayConfig)
        return New-TrayProfileMenuImage `
            -ProfileId $ProfileId `
            -IsActive ($ProfileId -eq $script:activeProfile) `
            -ShowSyncBadge $true `
            -FavoriteBadge $favoriteBadge
    }
    if (-not [string]::IsNullOrWhiteSpace($ProfileId)) {
        $profile = $null
        $category = "Other"
        $accent = Get-TrayProfileAccentColor -ProfileId $ProfileId -Profile $profile -Fallback $dimColor
        $gameGroup = Get-TrayProfileGameGroup -ProfileId $ProfileId -Profile $profile
        $modeBadge = if ("$ProfileId" -match '(?i)capture') {
            "capture"
        }
        elseif ("$ProfileId" -match '(?i)-hdr($|-)') {
            "hdr"
        }
        else {
            ""
        }
        $desc = Format-TrayDisplayCopy -Text $rawDesc
        $favoriteBadge = if (Get-Command Test-Favorite -ErrorAction SilentlyContinue) {
            Test-Favorite -ProfileId $ProfileId -Config $script:TrayConfig
        }
        else {
            $false
        }
        if ($ProfileId -eq $script:activeProfile -and (Get-Command New-ActiveGameBitmap -ErrorAction SilentlyContinue)) {
            return New-ActiveGameBitmap `
                -GameGroup $gameGroup `
                -Color $accent `
                -Category $category `
                -ModeBadge $modeBadge `
                -FavoriteBadge $favoriteBadge `
                -VerificationBadge $verificationBadge
        }
        if ($favoriteBadge -and (Get-Command New-FavoriteGameBitmap -ErrorAction SilentlyContinue)) {
            return New-FavoriteGameBitmap `
                -GameGroup $gameGroup `
                -Color $accent `
                -Category $category `
                -ModeBadge $modeBadge
        }
        if (Get-Command New-GameSyncBadgeBitmap -ErrorAction SilentlyContinue) {
            return New-GameSyncBadgeBitmap `
                -GameGroup $gameGroup `
                -Color $accent `
                -Category $category `
                -SyncMode "agnostic" `
                -ModeBadge $modeBadge
        }
    }
    if ($verificationBadge) {
        return New-ActionBitmap -Action "Search" -Color $script:Colors.AccentBlue
    }
    $lastActionImage = New-TrayLastActionStatusBitmap -LastActionText $LastActionText -FallbackColor $dimColor
    if ($lastActionImage) { return $lastActionImage }
    return New-ActionBitmap -Action "Info" -Color $dimColor
}

function Get-TrayProfileDisplayName {
    param([AllowNull()][string]$ProfileId)

    if ([string]::IsNullOrWhiteSpace($ProfileId)) { return "Profile not reported" }
    if ($script:Profiles -and $script:Profiles.Contains($ProfileId)) {
        $profile = $script:Profiles[$ProfileId]
        if ($profile -and -not [string]::IsNullOrWhiteSpace("$($profile.Name)")) {
            return (Format-TrayDisplayCopy -Text "$($profile.Name)")
        }
    }
    return (Format-TrayUserFacingText -Text $ProfileId)
}

function Get-TrayProfileObjectDisplayName {
    param(
        [AllowNull()][object]$Profile,
        [AllowNull()][string]$Fallback = ""
    )

    if ($Profile -and -not [string]::IsNullOrWhiteSpace("$($Profile.Name)")) {
        return (Format-TrayDisplayCopy -Text "$($Profile.Name)")
    }
    if (-not [string]::IsNullOrWhiteSpace($Fallback)) {
        return (Format-TrayUserFacingText -Text $Fallback)
    }
    return "computa"
}

function Get-ActiveTrayProfileRecord {
    $profileId = if ([string]::IsNullOrWhiteSpace([string]$script:activeProfile)) {
        $null
    }
    else {
        "$($script:activeProfile)"
    }

    $profile = $null
    $inCatalog = $false
    if ($profileId -and $script:Profiles -and $script:Profiles.Contains($profileId)) {
        $profile = $script:Profiles[$profileId]
        $inCatalog = ($null -ne $profile)
    }

    $displayName = if ($inCatalog -and $profile -and -not [string]::IsNullOrWhiteSpace("$($profile.Name)")) {
        Format-TrayDisplayCopy -Text "$($profile.Name)"
    }
    elseif ($profileId) {
        Format-TrayUserFacingText -Text $profileId
    }
    else {
        "No profile active"
    }

    return [pscustomobject]@{
        Id = $profileId
        Profile = $profile
        DisplayName = $displayName
        InCatalog = $inCatalog
    }
}

function Get-TrayProfileAccentColor {
    param(
        [AllowNull()][string]$ProfileId,
        [AllowNull()][object]$Profile,
        [System.Drawing.Color]$Fallback = [System.Drawing.Color]::White
    )

    if (-not $Profile -and -not [string]::IsNullOrWhiteSpace($ProfileId) -and $script:Profiles -and $script:Profiles.Contains($ProfileId)) {
        $Profile = $script:Profiles[$ProfileId]
    }

    $category = if ($Profile -and $Profile.Cat) { "$($Profile.Cat)" } else { "Other" }
    $baseColor = if (Get-Command Get-CategoryColor -ErrorAction SilentlyContinue) {
        Get-CategoryColor -Category $category -Fallback $Fallback
    }
    else {
        $Fallback
    }

    if (Get-Command Get-GameAccentColor -ErrorAction SilentlyContinue) {
        $gameGroup = Get-TrayProfileGameGroup -ProfileId $ProfileId -Profile $Profile
        return Get-GameAccentColor -GameGroup $gameGroup -FallbackColor $baseColor
    }

    return $baseColor
}

function Set-TrayStatusHeroImage {
    param(
        [AllowNull()][string]$ProfileId,
        [AllowNull()][object]$Profile,
        [switch]$ActiveBadge,
        [switch]$PendingApplyBadge,
        [switch]$WindowsRestartBadge,
        [switch]$VerificationBadge
    )

    if (-not $script:statusItem) { return }
    if ([string]::IsNullOrWhiteSpace($ProfileId)) {
        Set-MenuItemImageSafe -Item $script:statusItem -NewImage $null
        [DarkThemeRenderer]::SetTileFace($script:statusItem, "", "", $null, $null)
        return
    }

    if (-not $Profile -and $script:Profiles -and $script:Profiles.Contains($ProfileId)) {
        $Profile = $script:Profiles[$ProfileId]
    }

    # If catalog metadata is stale, keep the status hero identifiable with the
    # same deterministic profile-id art used by toasts.
    $category = if ($Profile -and $Profile.Cat) { "$($Profile.Cat)" } else { "Other" }
    $accent = Get-TrayProfileAccentColor -ProfileId $ProfileId -Profile $Profile -Fallback $script:Colors.AccentGreen
    $gameGroup = Get-TrayProfileGameGroup -ProfileId $ProfileId -Profile $Profile
    $variant = if ($Profile -and $Profile.Variant) { "$($Profile.Variant)" } else { "" }
    $modeBadge = if ("$ProfileId" -match '(?i)capture' -or $variant -match '(?i)capture') {
        "capture"
    }
    elseif ($variant -match '(?i)\bHDR\b' -or "$ProfileId" -match '(?i)-hdr($|-)' ) {
        "hdr"
    }
    else {
        ""
    }
    $favoriteBadge = (Test-Favorite -ProfileId $ProfileId -Config $script:TrayConfig)
    $heroImage = if ($ActiveBadge -and (Get-Command New-ActiveGameBitmap -ErrorAction SilentlyContinue)) {
        New-ActiveGameBitmap `
            -GameGroup $gameGroup `
            -Color $accent `
            -Category $category `
            -ModeBadge $modeBadge `
            -FavoriteBadge $favoriteBadge `
            -PendingApplyBadge ([bool]$PendingApplyBadge) `
            -WindowsRestartBadge ([bool]$WindowsRestartBadge) `
            -VerificationBadge ([bool]$VerificationBadge)
    }
    elseif ($favoriteBadge -and (Get-Command New-FavoriteGameBitmap -ErrorAction SilentlyContinue)) {
        New-FavoriteGameBitmap `
            -GameGroup $gameGroup `
            -Color $accent `
            -Category $category `
            -SyncMode "agnostic" `
            -ModeBadge $modeBadge
    }
    elseif (-not [string]::IsNullOrWhiteSpace($modeBadge) -and (Get-Command New-GameSyncBadgeBitmap -ErrorAction SilentlyContinue)) {
        New-GameSyncBadgeBitmap `
            -GameGroup $gameGroup `
            -Color $accent `
            -Category $category `
            -SyncMode "agnostic" `
            -ModeBadge $modeBadge
    }
    elseif (Get-Command New-GameBitmap -ErrorAction SilentlyContinue) {
        New-GameBitmap -GameGroup $gameGroup -Color $accent -Category $category
    }
    else {
        $null
    }

    Set-MenuItemImageSafe -Item $script:statusItem -NewImage $heroImage
    # The card shows the game's own logo where there is one (state lives in
    # the card's eyebrow and color); a logo read later arrives via SetGameArt.
    [DarkThemeRenderer]::SetTileFace($script:statusItem, "", "", $gameGroup, (Get-TrayGameLogo -GameGroup $gameGroup))
}

function Set-TrayActiveStatusItemFromState {
    if (-not $script:statusItem) { return }

    if ($script:BackendProfileStateUnavailable) {
        $script:statusItem.Text = "Profile state unavailable|Session actions paused; backend state unreadable"
        $script:statusItem.AccessibleDescription = "STATE UNREADABLE"
        $script:statusItem.ForeColor = $script:Colors.AccentAmber
        return
    }

    $activeRecord = Get-ActiveTrayProfileRecord
    if (-not $activeRecord.Id) {
        $script:statusItem.Text = "Ready|No profile active"
        $script:statusItem.AccessibleDescription = "STATUS"
        $script:statusItem.ForeColor = $script:Colors.AccentGreen
        Set-TrayStatusHeroImage -ProfileId $null -Profile $null
        return
    }

    $profileDisplayName = if (
        $activeRecord.InCatalog -and
        $activeRecord.Profile -and
        -not [string]::IsNullOrWhiteSpace("$($activeRecord.Profile.Name)")
    ) {
        Format-TrayDisplayCopy -Text "$($activeRecord.Profile.Name)"
    }
    else {
        "$($activeRecord.DisplayName)"
    }
    $pendingApplyText = Get-ActiveProfilePendingApplyText
    $rebootPendingText = Get-ActiveProfileRebootPendingText
    $verificationProgressText = Get-ActiveProfileVerificationInProgressText
    if ($pendingApplyText) {
        $pendingStatusLabel = if ($script:ActiveProfileVerificationStatus -eq "mismatch") { "Profile mismatch" } else { "Pending profile fix" }
        $script:statusItem.Text = "$profileDisplayName|${pendingStatusLabel}: $pendingApplyText"
        $script:statusItem.AccessibleDescription = $pendingStatusLabel.ToUpperInvariant()
        $script:statusItem.ForeColor = $script:Colors.AccentAmber
        Set-TrayStatusHeroImage -ProfileId $activeRecord.Id -Profile $activeRecord.Profile -ActiveBadge -PendingApplyBadge
        return
    }
    if ($rebootPendingText) {
        $script:statusItem.Text = "$profileDisplayName|Windows restart required: $rebootPendingText"
        $script:statusItem.AccessibleDescription = "RESTART WINDOWS"
        $script:statusItem.ForeColor = $script:Colors.AccentAmber
        Set-TrayStatusHeroImage -ProfileId $activeRecord.Id -Profile $activeRecord.Profile -ActiveBadge -WindowsRestartBadge
        return
    }
    if ($verificationProgressText) {
        $script:statusItem.Text = "$profileDisplayName|Checking profile state..."
        $script:statusItem.AccessibleDescription = "CHECKING"
        $script:statusItem.ForeColor = $script:Colors.AccentBlue
        Set-TrayStatusHeroImage -ProfileId $activeRecord.Id -Profile $activeRecord.Profile -ActiveBadge -VerificationBadge
        return
    }

    if (-not $activeRecord.InCatalog) {
        $script:statusItem.Text = "$($activeRecord.DisplayName)|Active profile not in current profile list"
        $script:statusItem.AccessibleDescription = "NOT IN PROFILE LIST"
        $script:statusItem.ForeColor = $script:Colors.AccentAmber
        Set-TrayStatusHeroImage -ProfileId $activeRecord.Id -Profile $null -ActiveBadge
        return
    }

    $manualStepText = Get-ActiveProfileManualStepText
    if ($manualStepText) {
        $script:statusItem.Text = "$profileDisplayName|$manualStepText"
        $script:statusItem.AccessibleDescription = "MANUAL STEP"
        $script:statusItem.ForeColor = $script:Colors.AccentAmber
        Set-TrayStatusHeroImage -ProfileId $activeRecord.Id -Profile $activeRecord.Profile -ActiveBadge
        return
    }

    $p = $activeRecord.Profile
    $statusName = Get-TrayProfileObjectDisplayName -Profile $p -Fallback $activeRecord.Id
    $statusSub = Format-TrayDisplayCopy -Text "$($p.Sub)"
    $script:statusItem.Text = "$statusName|$statusSub"
    $script:statusItem.AccessibleDescription = "ACTIVE PROFILE"
    $script:statusItem.ForeColor = Get-TrayProfileAccentColor -ProfileId $activeRecord.Id -Profile $p -Fallback $script:Colors.AccentGreen
    Set-TrayStatusHeroImage -ProfileId $activeRecord.Id -Profile $p -ActiveBadge
}

function Get-QuickPanelEmptyStatus {
    $activeRecord = Get-ActiveTrayProfileRecord
    $favoriteIds = @(
        @($script:TrayConfig.favorites) |
            Where-Object { -not [string]::IsNullOrWhiteSpace("$_") } |
            ForEach-Object { "$_" }
    )

    $loadedFavoriteCount = 0
    foreach ($favId in $favoriteIds) {
        if ($script:Profiles -and $script:Profiles.Contains($favId)) {
            $loadedFavoriteCount++
        }
    }

    $activeMissing = ($activeRecord.Id -and -not $activeRecord.InCatalog)
    $favoritesMissing = ($favoriteIds.Count -gt 0 -and $loadedFavoriteCount -eq 0)

    if ($activeMissing -and $favoritesMissing) {
        return [pscustomobject]@{
            Message = "Active profile and favorites are not in the current profile list."
            LastAction = "Quick Panel empty: profile list mismatch"
            ProfileId = "$($activeRecord.Id)"
        }
    }
    if ($activeMissing) {
        return [pscustomobject]@{
            Message = "Active profile is not in the current profile list: $($activeRecord.DisplayName)."
            LastAction = "Quick Panel empty: active profile missing"
            ProfileId = "$($activeRecord.Id)"
        }
    }
    if ($favoritesMissing) {
        return [pscustomobject]@{
            Message = "Favorite profiles are not in the current profile list."
            LastAction = "Quick Panel empty: favorites missing"
            ProfileId = "$($favoriteIds[0])"
        }
    }

    return [pscustomobject]@{
        Message = "No active profile or favorites to show."
        LastAction = "Quick Panel empty"
        ProfileId = $null
    }
}

function Get-TrayProfilePreviewText {
    param(
        [string]$ProfileId,
        [object]$Profile
    )

    if (-not $Profile -and $script:Profiles -and $script:Profiles.Contains($ProfileId)) {
        $Profile = $script:Profiles[$ProfileId]
    }
    if (-not $Profile) { return "Preview: $(Format-TrayUserFacingText -Text $ProfileId)" }

    $parts = [System.Collections.Generic.List[string]]::new()
    $groupName = if (-not [string]::IsNullOrWhiteSpace("$($Profile.GroupName)")) {
        Format-TrayDisplayCopy -Text "$($Profile.GroupName)"
    }
    elseif (-not [string]::IsNullOrWhiteSpace("$($Profile.Name)")) {
        Format-TrayDisplayCopy -Text "$($Profile.Name)"
    }
    else {
        Format-TrayUserFacingText -Text $ProfileId
    }
    [void]$parts.Add("Preview: $groupName")

    if (-not [string]::IsNullOrWhiteSpace("$($Profile.Variant)")) {
        Add-UniqueTrayMessage -Target $parts -Message (Format-TrayDisplayCopy -Text "$($Profile.Variant)")
    }
    elseif (-not [string]::IsNullOrWhiteSpace("$($Profile.Cat)")) {
        Add-UniqueTrayMessage -Target $parts -Message (Format-TrayDisplayCopy -Text "$($Profile.Cat)")
    }

    if (-not [string]::IsNullOrWhiteSpace("$($Profile.SyncMode)")) {
        Add-UniqueTrayMessage -Target $parts -Message (Format-TrayDisplayCopy -Text "$($Profile.SyncMode)")
    }

    return (@($parts) -join "  |  ")
}

function Set-TrayProfileHoverPreview {
    <#
    .SYNOPSIS
    Shows the hovered profile's summary in the root menu's footer strip.

    .DESCRIPTION
    Row hover stays layout-neutral: no item text or size changes (rewriting the
    hero or footer text made WinForms recalculate the popup width). The
    renderer draws the summary over the fixed-size footer strip, which is only
    repainted.
    #>
    param([string]$ProfileId)

    if (-not $script:statusBarItem -or -not ("DarkThemeRenderer" -as [type])) { return }
    if (-not $script:Profiles -or -not $script:Profiles.Contains($ProfileId)) { return }
    $summary = Format-TrayDisplayCopy -Text "$($script:Profiles[$ProfileId].Sub)"
    if ([string]::IsNullOrWhiteSpace($summary)) { return }

    [DarkThemeRenderer]::HoverDetailHost = $script:statusBarItem
    [DarkThemeRenderer]::HoverDetail = $summary
    $script:statusBarItem.Invalidate()
}

function Clear-TrayProfileHoverPreview {
    if (-not ("DarkThemeRenderer" -as [type]) -or [string]::IsNullOrEmpty([DarkThemeRenderer]::HoverDetail)) { return }
    [DarkThemeRenderer]::HoverDetail = ""
    if ($script:statusBarItem) { $script:statusBarItem.Invalidate() }
}

# Background-load cue in the footer strip while the menu is open. Paint-only,
# like the hover detail: the renderer adds it only in free space (see
# DarkThemeRenderer.LoadCue), so a quiet machine's strip is unchanged.
$script:TrayLoadCueTimer = $null
$script:TrayLoadCueTicks = 0

function Set-TrayLoadCueFromSnapshot {
    param($Snapshot)

    $chip = ""
    $detail = ""
    if ($Snapshot -and $Snapshot.cue -and [bool]$Snapshot.cue.notable) {
        $chip = "CPU {0:0}%" -f [double]$Snapshot.cpu_percent
        $detail = [string]$Snapshot.cue.detail
    }
    if ([DarkThemeRenderer]::LoadCueChip -eq $chip -and [DarkThemeRenderer]::LoadCue -eq $detail) { return }
    [DarkThemeRenderer]::LoadCueHost = $script:statusBarItem
    [DarkThemeRenderer]::LoadCueChip = $chip
    [DarkThemeRenderer]::LoadCue = $detail
    $script:statusBarItem.Invalidate()
}

function Get-FreshBackgroundLoadSnapshot {
    foreach ($role in @("session", "panel", "menu")) {
        $snapshot = Read-BackgroundLoadSnapshot -Role $role
        if ($snapshot) { return $snapshot }
    }
    return $null
}

function Stop-TrayLoadCueWatch {
    if (-not $script:TrayLoadCueTimer) { return }
    $script:TrayLoadCueTimer.Stop()
    $script:TrayLoadCueTimer.Dispose()
    $script:TrayLoadCueTimer = $null
}

function Start-TrayLoadCueWatch {
    <#
    .SYNOPSIS
    Menu opened: show the cue from any fresh snapshot right away and keep it
    current for a few seconds. Sampling, when needed, starts on the first
    timer tick, after the menu has painted; nothing here waits.
    #>
    Stop-TrayLoadCueWatch
    if (-not $script:statusBarItem -or -not ("DarkThemeRenderer" -as [type])) { return }
    Set-TrayLoadCueFromSnapshot -Snapshot (Get-FreshBackgroundLoadSnapshot)
    $script:TrayLoadCueTicks = 0
    $script:TrayLoadCueTimer = New-Object System.Windows.Forms.Timer
    $script:TrayLoadCueTimer.Interval = 500
    $script:TrayLoadCueTimer.Add_Tick({ Update-TrayLoadCueWatch })
    $script:TrayLoadCueTimer.Start()
}

function Update-TrayLoadCueWatch {
    $script:TrayLoadCueTicks++
    $snapshot = Get-FreshBackgroundLoadSnapshot
    if (-not $snapshot -and $script:TrayLoadCueTicks -eq 1) {
        # One sample (about 2 s) in the background, at most once per
        # freshness window however often the menu opens.
        $menuHelper = $script:BackgroundLoadHelpers["menu"]
        if (-not $menuHelper -or
            ([DateTime]::UtcNow - $menuHelper.StartedAt).TotalSeconds -ge $script:BackgroundLoadFreshSeconds) {
            [void](Start-BackgroundLoadHelper -Role "menu" -IntervalMs 1500 -Top 3 -Samples 1 -GamePid (Get-BackgroundLoadGamePid))
        }
    }
    Set-TrayLoadCueFromSnapshot -Snapshot $snapshot
    if ($script:TrayLoadCueTicks -ge 20) { Stop-TrayLoadCueWatch }
}

function Register-TrayProfileHoverPreview {
    param(
        [System.Windows.Forms.ToolStripMenuItem]$Item,
        [string]$ProfileId
    )

    if (-not $Item -or [string]::IsNullOrWhiteSpace($ProfileId)) { return }
    $capturedProfileId = $ProfileId
    $Item.Add_MouseEnter({
        Set-TrayProfileHoverPreview -ProfileId $capturedProfileId
    }.GetNewClosure())
    $Item.Add_MouseLeave({
        Clear-TrayProfileHoverPreview
    }.GetNewClosure())
}

function Get-RecentProfileTooltipText {
    param(
        [object]$Profile,
        [object]$Entry
    )

    $parts = [System.Collections.Generic.List[string]]::new()
    if ($Profile -and -not [string]::IsNullOrWhiteSpace("$($Profile.Sub)")) {
        [void]$parts.Add((Format-TrayDisplayCopy -Text "$($Profile.Sub)"))
    }
    if ($Entry) {
        $recordedAt = if ($Entry.PSObject.Properties["recorded_at"]) { $Entry.recorded_at } else { $null }
        $timestamp = if ($recordedAt) { $recordedAt } elseif ($Entry.PSObject.Properties["timestamp"]) { $Entry.timestamp } else { $null }
        $displayTime = Format-TrayTimestamp -Value $timestamp
        if ($displayTime -ne "time unknown") {
            [void]$parts.Add("Last applied: $displayTime")
        }
    }
    return (($parts | Where-Object { -not [string]::IsNullOrWhiteSpace("$_") }) -join "`n")
}


# ============================================================================
# SEARCH / FILTER
# ============================================================================

function Find-Profiles {
    <#
    .SYNOPSIS
    Fuzzy-matches profiles by search query.
    #>
    param([string]$Query)

    if (-not $Query -or $Query.Length -eq 0) {
        return $script:Profiles.Keys
    }

    $q = $Query.ToLower()
    $matches = @()

    foreach ($id in $script:Profiles.Keys) {
        $p = $script:Profiles[$id]
        $searchText = "$id $($p.Name) $($p.GroupName) $($p.Variant) $($p.Sub) $($p.Cat) $($p.Desc)".ToLower()

        # Exact substring match
        if ($searchText -like "*$q*") {
            $matches += $id
            continue
        }

        # Fuzzy: check if all characters appear in order
        $qi = 0
        $matched = $true
        foreach ($char in $q.ToCharArray()) {
            $pos = $searchText.IndexOf($char, $qi)
            if ($pos -lt 0) { $matched = $false; break }
            $qi = $pos + 1
        }
        if ($matched) { $matches += $id }
    }

    return $matches
}

function Get-TraySearchResultGameGroups {
    param(
        [object[]]$MatchedIds,
        [int]$Count = 3
    )

    $groups = [System.Collections.Generic.List[string]]::new()
    $seen = @{}
    foreach ($id in @($MatchedIds)) {
        if ([string]::IsNullOrWhiteSpace("$id")) { continue }
        if (-not $script:Profiles -or -not $script:Profiles.Contains($id)) { continue }
        $profile = $script:Profiles[$id]
        $gameGroup = Get-TrayProfileGameGroup -ProfileId "$id" -Profile $profile
        if ([string]::IsNullOrWhiteSpace($gameGroup)) { continue }
        $key = "$gameGroup".Trim().ToLowerInvariant()
        if ($seen.ContainsKey($key)) { continue }
        $seen[$key] = $true
        [void]$groups.Add("$gameGroup")
        if ($groups.Count -ge $Count) { break }
    }
    return @($groups)
}

function Set-TraySearchStatus {
    param(
        [string]$Query,
        [object[]]$MatchedIds
    )

    if (-not $script:searchStatusItem) { return }

    $fullQuery = "$Query".Trim()
    if ([string]::IsNullOrWhiteSpace($fullQuery)) {
        $script:searchStatusItem.Visible = $false
        $script:searchStatusItem.AccessibleDescription = ""
        return
    }
    $cleanQuery = $fullQuery
    if ($cleanQuery.Length -gt 28) {
        $cleanQuery = $cleanQuery.Substring(0, 28) + "..."
    }

    $matchCount = @($MatchedIds).Count
    $plural = if ($matchCount -eq 1) { "match" } else { "matches" }
    if ($matchCount -eq 0) {
        $script:searchStatusItem.Text = "SEARCH: no matches | $cleanQuery"
        $script:searchStatusItem.ForeColor = $script:Colors.AccentAmber
        $script:searchStatusItem.ToolTipText = "No profile matches: $fullQuery"
        $script:searchStatusItem.AccessibleDescription = "SEARCH|NONE"
        Set-MenuItemImageSafe -Item $script:searchStatusItem -NewImage (New-ActionBitmap -Action "Search" -Color $script:Colors.AccentAmber)
    }
    else {
        $script:searchStatusItem.Text = "SEARCH: $matchCount $plural | $cleanQuery"
        $script:searchStatusItem.ForeColor = $script:Colors.AccentGold
        $tooltipCount = if ($matchCount -eq 1) { "1 profile match" } else { "$matchCount profile matches" }
        $script:searchStatusItem.ToolTipText = "${tooltipCount}: $fullQuery"
        $script:searchStatusItem.AccessibleDescription = if ($matchCount -eq 1) { "SEARCH|MATCH" } else { "SEARCH|MATCHES" }
        $matchedGameGroups = Get-TraySearchResultGameGroups -MatchedIds $MatchedIds -Count 3
        if ($matchedGameGroups.Count -gt 0 -and (Get-Command New-GameMosaicBitmap -ErrorAction SilentlyContinue)) {
            Set-MenuItemImageSafe -Item $script:searchStatusItem -NewImage (
                New-GameMosaicBitmap -GameGroups $matchedGameGroups -Color $script:Colors.AccentGold -Category "Other"
            )
        }
        else {
            Set-MenuItemImageSafe -Item $script:searchStatusItem -NewImage (New-ActionBitmap -Action "Search" -Color $script:Colors.AccentGold)
        }
    }
    $script:searchStatusItem.Visible = $true
}

