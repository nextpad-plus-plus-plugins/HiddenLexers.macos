# HiddenLexers for Nextpad++ (macOS)

macOS port of the Windows Notepad++ plugin **HiddenLexers** (pryrt, GPL-3).
Enables "hidden" Lexilla lexers the editor ships but doesn't activate:
`plugins/Config/HiddenLexers/HiddenLexers.json` maps file extensions to a
lexer name plus per-style colors/fontStyle, 9 keyword lists and lexer
properties, applied on every buffer activation. Ships with example mappings
for asciidoc, markdown and stata (see `ExampleJsonFiles.md` /
`KnownProperties.md` from upstream).

Menu: Plugins ▸ HiddenLexers — Edit Config / Reread Config / About.
The config is also re-read automatically when the JSON is saved in Nextpad++.

## Host version note

**Requires Nextpad++ 1.1.5**: public 1.1.4 defines `NPPM_CREATELEXER` in the
header but does not dispatch it. On 1.1.4 the plugin no-ops gracefully (one
status-bar notice); on 1.1.5+ it is fully functional. Everything is gated in
code.

## Port notes

- `NPPM_CREATELEXER` takes a UTF-8 name here (Windows: wchar_t*); the host's
  statically linked full Lexilla answers for any lexer name.
- Editor default colors come from the live view's `STYLE_DEFAULT` (theme- and
  version-correct); styles re-assert on `NPPN_WORDSTYLESUPDATED` /
  `NPPN_DARKMODECHANGED`.
- Per-tab editor views fit upstream's per-activation re-apply model exactly.

## Build

```sh
cmake -B build -DCMAKE_BUILD_TYPE=Release
make -C build -j8
make -C build install   # → ~/Library/Application Support/Nextpad++/plugins/HiddenLexers/
```
