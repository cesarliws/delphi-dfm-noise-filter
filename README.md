# DFM Noise Filter

**English** | [Português](README.pt-BR.md)

A design-time package for Delphi 10.4 Sydney. It keeps the noise the IDE produces when it opens a form out of the saved `.dfm`: `Explicit*` properties, a changed `ColorSchemeName`, lost `Images`/`ImageIndex` links, new defaults, reordered properties and objects, shifted `[n]` indexes and empty inherited objects. Only the changes made during the session reach the file.

## How it works

1. **When the form is opened in the designer**, the package keeps the `.dfm` from disk (the *original*) and a snapshot of the form as the IDE would write it at that moment (the *baseline*, which already contains the loading noise). The snapshot is taken by writing the designer's root with a `TWriter`, not through `GetFormResource`, which can show validation dialogs.
2. **After the IDE saves**, it takes another snapshot. Whatever differs between the two was done in this session: Object Inspector, mouse, component editors (cxGrid, LayoutControl), collections, renames and changes coming from the ancestor.
3. **The merge** takes the structure from the saved file (components, names, order) and, for each object, the properties from the original. The exceptions are the properties changed in the session, which come from the saved file. Objects the IDE removed without the user deleting them are put back. Inherited objects the IDE created only as noise are dropped.
4. The `.dfm` is written again with the **same date/time** the IDE gave it, so the IDE doesn't ask to reload it.

## Special cases

- **Binary DFM**: not filtered.
- **Editing as text (Alt+F12)**: the text the IDE shows already contains the designer's noise. When the designer closes, the package keeps the state of the form and the text as it was opened. When the text is saved, only the lines you changed are kept. When you go back to the designer, what was changed as text counts as your change on the next save. The file's encoding (win1252 or UTF-8) is still decided by the IDE.
- **File changed on disk** (pull/checkout with the IDE open) and reloaded: the package starts over with the new file.
- **Designer recreated without the file changing**: whatever differs from the baseline is kept when saving, and the baseline isn't taken again.
- **Renamed component**: the IDE reports it and the merge follows.
- **Controls inside a `TdxLayoutControl`**: `Left`, `Top`, `Width`, `Height` and `TabOrder` are computed by the layout (the size lives in the item, in `ControlOptions.OriginalWidth/Height`), so they always stay as in the file. Switching tabs in the designer doesn't pollute the diff. The list is configurable (`ManagedProps`).
- **Opening the unit and first display (F12)**: the IDE loads the form in memory when the unit is opened, even if only the code is shown. The first time the form is displayed, its controls are created and the layouts calculated. For 5 seconds after each of these moments, designer notifications don't count as edits.
- **Object order and `[n]` indexes**: they go back to the original unless they changed in the session (Bring to Front/Send to Back, for example). This covers dxBar, which reorganizes its items by category when loading, and the indexes of inherited forms, which shift when the base form changes.
- **Base forms opened implicitly**: to open an inherited form, the IDE loads the parent form as a module, even without a tab. If loading "dirties" the parent, Save All writes it. The filter tracks these modules too.
- **Links to modules that aren't loaded** (a data module that isn't in the active project, for example): if the IDE asks whether to remove the links when saving, the filter keeps them in the file.
- **Known limitation**: if the IDE omits an inherited object in the same container where the user reordered objects, the object is put back, but may end up in another position in the file. This changes nothing when loading (an inherited object's position comes from the ancestor or from `[n]`), only the diff.
- **Any error**: the file stays exactly as the IDE wrote it, and the error is shown in the log and in Messages.

## The .dpr uses clause (optional)

When the project structure changes (a unit added, removed or renamed, a form renamed, some Project Options), the IDE regenerates the whole `uses` clause of the `.dpr` from its own list of project units. `{$IFDEF}`/`{$ELSE}` blocks, comments and units it doesn't manage can be lost or moved, and a new unit can land inside a trailing `{$IFDEF}`.

With **Keep the .dpr uses clause** on, the package keeps the text of each open `.dpr` and follows your own edits to it. When the IDE rewrites the clause, it's rebuilt from the previous text with only the real change, directly in the editor:

- a unit removed from the project: only its line goes;
- a unit added (or a unit the IDE adds itself, as `Vcl.Themes` for styles): it goes after the last entry outside any conditional directive;
- a unit renamed (Save As), or a form renamed: only that entry changes, in place;
- directives, comments, units without `in '...'` and duplicates in `{$IFDEF}`/`{$ELSE}` stay as they were.

A change of the clause counts as the IDE's when a project notification came in the last 5 seconds, or when the `.dpr` isn't the file in the active editor. If a change can't be applied safely, the clause stays as the IDE wrote it and the log says why. The `begin..end` block (`Application.CreateForm`, title) is left as the IDE writes it. This option is off by default and, for now, was only tested with sample projects.

## Installation

1. Open `DfmNoiseFilter.dpk` in Delphi 10.4, right-click the project and use **Build**, then **Install**.
2. The menu is under **Tools → DFM Noise Filter**:
   - **Enabled**: turns the filter on/off. When off, the IDE saves as usual; useful as "save without filter".
   - **Close all forms**: closes all forms. Those that are the same as when they were opened (not counting what layouts compute) and whose `.pas` isn't modified are closed **without asking and without saving**; the others are closed normally, with the prompt. Inherited forms are closed before their parents.
   - **Keep the .dpr uses clause when the IDE rewrites it** (off by default): see the section above.
   - **Save forms that only have IDE noise** (off by default): forms the IDE marks as modified only because of noise are saved silently. The file on disk doesn't change, and the IDE stops asking "save changes?" when closing. Only for forms open for more than 5 seconds, at most 3 times in a row per form. In forms that inherit from the same parent or share data modules, saving one marks the others as modified again, which is why it's off by default; prefer **Close all forms**.
   - **Log**: `errors only`, `one line per save` (default), `detailed` (what was discarded, grouped by container) and `diagnostic` (everything, line by line, plus copies of the files involved).
   - **Open log file**: opens `%TEMP%\DfmNoiseFilter\DfmNoiseFilter.log`.
   - **Track forms already open**: starts tracking forms opened before the package was loaded.
   - **Reload settings from the registry**: reads the settings again without restarting the IDE.
3. The editor tab's right-click menu gets **Close All**, right below **Close Page**. It does the same as **Close all forms** and then also closes the other open files (units without a form, text files), with the IDE's usual prompt if they have changes. Projects aren't closed.

## Settings (`HKCU\Software\DfmNoiseFilter`)

The package creates the values with their defaults the first time it loads.

| Value | Type | Default |
|---|---|---|
| `Enabled` | boolean | on |
| `AutoSaveNoise` | boolean | off |
| `LogLevel` | integer | `1` (0 = errors only, 1 = one line per save, 2 = detailed, 3 = diagnostic) |
| `ProtectDpr` | boolean | off |
| `ManagedProps` | string | `TdxLayoutControl=Left,Top,Width,Height,TabOrder,ExplicitLeft,ExplicitTop,ExplicitWidth,ExplicitHeight` |

`ManagedProps` lists, per container class, the child properties the container itself computes. They always stay as in the file, unless the component is new. To add another container, separate it with `;`, for example: `TdxLayoutControl=Left,Top,...;TMyPanel=Left,Top`. After editing, use **Reload settings from the registry**.

## Checking it

1. Set the log to **detailed**.
2. Open a form that usually gets "dirty", change nothing and save with Ctrl+S.
   - Expected: in the log, `N IDE changes discarded, 0 changes kept`, and an empty `git diff` for the `.dfm`.
3. Change a Caption, move a control and save.
   - Expected: `git diff` shows **only** those changes.
4. If something goes wrong, turn the filter off in **Tools → DFM Noise Filter → Enabled**, set the log to **diagnostic**, repeat and keep the log and the diff.

## Files

| File | What it is |
|---|---|
| `DfmText.pas` | Text DFM parser/writer (byte-exact round trip) |
| `DfmMerge.pas` | Snapshot comparison (`ComputeDfmChanges`) and merge (`MergeDfmText`) |
| `DprUses.pas` | `.dpr` uses clause parser and merge (`MergeDprUses`) |
| `DprGuard.pas` | `.dpr` integration with the IDE (project notifier, editor buffer) |
| `DfmNoiseFilterReg.pas` | IDE integration (notifiers, menus, log) |
| `tests/TestIdentity.dpr` | Reads and writes back every DFM in a folder and checks they're identical |
| `tests/TestMerge.dpr` + `tests/gen_cases.py` | Generates cases with noise and with user edits from real DFMs and checks the merge |
| `tests/TestDpr.dpr` + `tests/dpr/` | `.dpr` cases (before, as the IDE rewrote it, expected) and their check |

The two core units also compile with Free Pascal (`{$mode delphi}`). The tests ran over about 200 text DFMs from a production project:
- identity: all byte-for-byte identical (27 thousand objects, 170 thousand properties);
- `.dpr`: 16 cases built from reported IDE behaviour (trailing `{$IFDEF}`, `{$IFDEF}`/`{$ELSE}` duplicates, comments, removal, Save As, form rename, styles, libraries);
- merge: 374 synthetic cases, with noise only and with noise plus edits, deletions, insertions, renames and reordering, plus real cases that come back identical to version control.

## License

MIT. See [LICENSE](LICENSE).

Copyright (c) 2026 Cesar Romero <cesarliws@gmail.com>
