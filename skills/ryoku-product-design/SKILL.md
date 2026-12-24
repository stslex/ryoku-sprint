---
name: ryoku-product-design
description: Design and review Ryoku interfaces, status bar widgets, popovers and settings windows. Use this skill for new designs, redesigns and UX reviews covering navigation, filters, notifications and multiple displays.
---

# Ryoku interface design

State the user's main task in one sentence. For a development panel, a useful task is “Find what needs my reply and open the right chat.” Check that the first screen answers the question and that the primary action takes one click.

## Before editing

1. Identify who owns sizing, focus and screen placement. Check the host contract, an adjacent widget and the project palette. In Ryoku, check which shell and compositor are active. If `Live: false`, report that only the configuration is available.
2. Capture the initial screen with fictional data. Walk through the main task and record the action count, focus loss and unexpected resizing. During a review, limit the output to findings and suggestions.
3. Keep the existing stack and conventions where they meet the user's needs. Use the values below as starting points for missing components and adapt them to the typeface, density and host constraints.

## Layout and typography

| Element | Starting values in logical pixels |
| --- | --- |
| Spacing | Use a 4-unit scale with an 8-unit base gap. Allow 8 between icon and text, 16 at panel edges and 16–24 between groups. |
| Text | Use Ryoku or Inter with Cyrillic support. Set the title at 18–20, rows at 14 and supporting text at 12–13. Use monospace for short IDs. |
| Controls | Use 48–56 for standard rows, 40–44 for compact rows and 16–20 for icons in targets of at least 32 × 32. |
| Motion | Aim for 120–200 ms. Respect the system and app preferences for reduced motion by removing translation and decorative animation. |

Use theme roles for the background, primary and secondary text, accents and focus. Give the row title the most space. Show the reason to act before the context. “Build failed · 3 comments” takes priority over a branch name. Use icons and labels to distinguish errors, pending actions and success in monochrome.

Check [Fluent 2 layout](https://fluent2.microsoft.design/layout), the [Carbon spacing scale](https://carbondesignsystem.com/elements/spacing/overview/) and [Atlassian spacing](https://atlassian.design/foundations/spacing/).

## Interaction

- **Status bar** — State what each indicator counts and reserve room for digits. Keep adjacent widgets in place during notifications. Link a notification to the specific item. Offer to reveal a filtered item or explain why it is unavailable.
- **Panel** — Pin the header and tabs. Use a single vertical scroll area. Track each tab's selection, expansion and position with stable IDs. Retain the focused row during refresh. In QML, account for host width and scale once and check for outer scrolling.
- **Rows** — Give click and Enter the same primary action. Provide a separate control for details. Space may preview a list item while retaining default behavior in buttons, fields and switches. Escape closes the nearest open layer. Provide accessible names, visible focus, a predictable traversal order and focus restoration.
- **Filters** — Put frequent filters above the list, show which ones apply and provide a reset. Distinguish an empty list, hidden results, loading, stale data and errors. Distinguish running, waiting, ready and read sessions. Count nested processes separately.
- **Settings** — Apply toggles and selections immediately. Save numbers when editing ends, including window close. If saving fails, restore the last confirmed value and explain the error nearby. Limit resets to the current section and offer undo. Require confirmation and verification for service connections.
- **Data** — Give settings a single owner. In React, send individual changes and render previews from the same model as the widget. Preserve independent edits from other windows. Use fictional hosts, titles and events in demos and tests. Keep secrets and work data out of screenshots, logs and Git.

See [Apple HIG](https://developer.apple.com/design/human-interface-guidelines/settings) for organizing settings and [Fluent Switch](https://fluent2.microsoft.design/components/web/react/core/switch/usage) for immediate changes. Use [Material 3 layouts](https://m3.material.io/foundations/layout/canonical-layouts) to choose between list and split views at different widths and the [Ant Design grid](https://ant.design/components/grid/) for complex forms.

## Verification

Choose the relevant cases. Compare before and after captures with identical data and exercise both keyboard and mouse controls.

| Case | Expected result |
| --- | --- |
| Two displays, panel edges, 100%, 125% and 150% scaling | The panel appears on the initiating display with one scroll area and all actions reachable. |
| Empty list, 1 and 20 rows, long Russian titles, both themes | The count and reason for action remain visible. Important data is available without hovering. |
| Tab switch and background refresh | Focus, position and expansion survive and nothing opens unexpectedly. |
| Toggle, Escape, reopen, reset one page | Edits persist. Reset leaves other sections intact. |
| Bulk action and undo after a new event | The affected count is exact and later changes survive. |

Distinguish device tests, simulated checks and unverified behavior. Name the specific risk if the host, a physical display or an accessibility tool was unavailable.
