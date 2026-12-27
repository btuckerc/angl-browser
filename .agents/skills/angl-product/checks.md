# Choosing evidence for angl

These examples come from earlier Mac regressions and reviews. Pick a case relevant to the request or design a better one.

| Task | Where to start | What a passing unit test can miss |
| --- | --- | --- |
| Search and keyboard focus | [Guide](../../../docs/guide.md#search-and-commands), `AnglCore/Omnibox.swift`, `Commands.swift`, `NavBar.swift`, `Palette.swift` | Try the same query in the floating palette, blank tab or toolbar as applicable. Where does Escape leave focus? |
| Tab recovery | [TabTreeTests](../../../Tests/AnglCoreTests/TabTreeTests.swift), `StoresTests.swift`, `BrowserWindowController.swift` | Restore a child into a collapsed tree with a matching ID in another Space. Check the selected page and its Container. |
| Sidebar and previews | `Sidebar.swift`, `TabPreview.swift`, `Style.swift` | Compare the same synthetic tabs at narrow and normal widths. Move quickly between rows, including a sleeping tab. Inspect the actual Mac view. |
| Playback | `Tests/*.test.mjs`, `WebEnvironment.swift`, `Tab.swift` | Try a buffer gap or a rapid channel switch in WebKit. A simulated player cannot establish audible continuity. |

For performance, compare the same workload and build configuration before and after. Check output quality too. Separate cold launches from warm repeats and record what would reverse the decision.
