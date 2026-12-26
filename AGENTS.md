# Sessionbar — notes for coding agents

Sessionbar is a macOS menu bar app (Swift, AppKit + SwiftUI) that lists recent Claude and
ChatGPT desktop sessions. See `README.md` for what it does and how it reads its data.

## Build and run

- `./build.sh` builds `build/Sessionbar.app`; `./build.sh --install` also copies it to
  `~/Applications` and relaunches it.
- It must build with the Xcode command-line tools alone (no full Xcode). That is why views
  use `@StateObject` with the small `Flag` class instead of `@State`: `@State` is a macro
  whose compiler plugin ships only with Xcode.

## Tests

- `Scripts/test.sh` builds, runs `sessionbar --self-test` (the limit calculations, no
  network) and reads the live usage figures twice to check they are stable. Run it after
  any change to `Sources/Usage.swift`, and add a check to `Sources/SelfTest.swift` for new
  parsing logic.
- The figures must equal what the Claude and ChatGPT apps themselves display (percent
  **left**). After changing how limits are read, compare against both apps' usage screens.
- Never print, log or store the Claude login token; describe failures by reason only.

## Keep the README screenshots current

`docs/panel-dark.png`, `docs/panel-light.png` and `docs/panel-signed-out.png` are rendered from the source with made-up
sample data. **Whenever a change alters how the panel looks** — layout, spacing, colours,
icons, text in the panel, a new or removed control, or the sample data itself — re-render
them in the same change:

```sh
Scripts/update-screenshots.sh
```

Then look at the images to confirm they show the change and nothing is clipped or
truncated, and commit them together with the code.

- Screenshots must only ever show the sample data from `Sources/Sample.swift`
  (`--sample`), never real session titles, folders or usage.
- If a change adds a new kind of row, state or control, extend the sample data so the
  screenshots show it.
- The render has no blurred backdrop and no live window behaviour; it checks layout only.

## Conventions

- The app icon and the header mark use Sessionbar's own indigo (`brand` in
  `Sources/PanelView.swift`, repeated in `Scripts/make-icon.swift`). Keep it distinct from
  Claude's orange and ChatGPT's colours. After changing the icon script, regenerate
  `Resources/AppIcon.icns` as described at the top of that script.

- Both apps' data is read-only. Never write to `~/Library/Application Support/Claude` or
  `~/.codex`.
- Everything read from those folders is an internal detail of the other app. Fail quietly
  (empty list, hidden row) when a file, table or field is missing.
