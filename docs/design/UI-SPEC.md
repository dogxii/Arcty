# Arcty UI spec

One page, enforced in code through `DS` (`Sources/Theme/DesignSystem.swift`). If a value isn't
here, it shouldn't be in a view: add a token first.

## Principles

- **Say it once.** A logo names the agent, so the text next to it says what the agent is doing.
  A state shown in the row isn't repeated in a badge, a tooltip and a header.
- **Quiet until needed.** Secondary actions (close, reopen, per-row buttons) appear on hover or
  for a moment after the action that makes them useful, not as permanent chrome.
- **Columns, not coordinates.** Every list in a panel shares the same columns, so icons and
  text line up down the whole sidebar.

## Spacing — `DS.Space`

Even numbers on a 4-pt rhythm: `xxs 2 · xs 4 · sm 6 · md 8 · lg 12 · xl 16 · xxl 24`.
Odd values (5, 7, 9) and one-off values are bugs.

## Type — `DS.Text`

| Role | Size | Use |
|---|---|---|
| `caption` | 11 | group labels, metadata, key caps, counts |
| `small` | 12 | nested rows, inspector lists, pane headers, secondary lines |
| `body` | 13 | sidebar rows, buttons, menus-in-views |
| `title` | 15 | the Omnibar query, empty-state titles |

Weights: regular; `.medium` for the selected/focused row; `.semibold` for headers. Monospace
only for code, diffs and paths that get copied (`DS.code`).

## Radius — `DS.radius*`

`radiusSmall 6` (buttons, nested highlights) · `radiusMedium 9` (rows, fields) · `radius 12`
(cards, popovers).

## Sidebar — `DS.Sidebar`

```
| 8 | 8 | icon 24 | 8 | text …                    | trailing 24 | 8 | 8 |
  ^inset ^row pad  ^center x = 28   ^text x = 48        ^center x = width − 28
```

- Every row (tabs, New Tab, worktrees, blueprints, Reopen Tab) uses these columns: icon
  centered at x = 28, text starting at x = 48, trailing buttons (20 × 20) centered in a 24-wide
  column mirroring the icon column, so × and + line up down the sidebar.
- Group labels ("Pinned", "Worktrees") start at x = 16, the icon column's left edge.
- Space pills: 28 tall, 16 horizontal padding (the first dot lands on x = 28), `radiusMedium`.
  The strip's top is flush with the top of the terminal card.
- Heights: row 32, nested pane row 26, section header 28. Rows are 2 apart; sections 12.
- Nested panes: tree guide at x = 28 (under the parent's icon); their 16-wide icon centered at
  x = 48 (where the parent's text starts), text 6 after; focus highlight starts 6 past the guide.
- Names never repeat what the row above says: shells sharing the tab's folder are "Shell 1…n".
- One line per row. A second line (worktree folder, pane path) goes in the tooltip.

## Panels

- Inspector: content inset 12; list rows 28. Its tab control is 28 tall with its top flush with
  the terminal card, like the sidebar's space strip, so the three columns start on one line.
- Omnibar: query bar 44, inset 12, rows 32.
- Pane header: 26 tall, 8 from the edge to the status dot / avatar, close button 18 at the right.
- Top bar: 38 tall; icon buttons 28 × 28 with 4 between them.

## Motion

`DS.ease` (fades, highlights), `DS.spring` (things that move), `DS.quickEase` (hover). Nothing
longer than 400 ms; all of it becomes a short fade under Reduce Motion.

## Checking

Screenshot the dev profile (`ARCTY_DEBUG_SHOW=…` hooks put hover states on screen) and measure
at 2×: icon centers and text starts must share an x down the sidebar.
