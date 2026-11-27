# Psych / Codename Engine → V-Slice converter

## Phone

Open the [mobile Psych Engine converter](https://ddkprime7355.github.io/fnf/), choose a ZIP, and convert in the browser. The selected ZIP stays on the device. The phone page understands legacy section charts, Psych 1.x strumlines and Psych v2 flat notes/strumlines. It builds a hidden level so converted songs can appear in Freeplay. Phone limits are 150 MiB compressed and 400 MiB unpacked.

## Large Psych Engine ZIPs (Windows)

For 1–2 GB Psych Engine ZIP mods, use the streaming converter on Windows PowerShell 7. It copies assets entry-by-entry instead of extracting the whole archive into RAM:

```powershell
pwsh -File .\tools\psych_to_vslice_large.ps1 `
  -InputZip "C:\Mods\large-psych-mod.zip" `
  -OutputFolder "C:\Mods\large-psych-vslice" `
  -PackageZip "C:\Mods\large-psych-vslice.zip"
```

The root is detected automatically. For a ZIP with multiple mods or a full game build, choose the internal folder with `-ModRootInZip "mods/my-mod"`. Original files are retained in `legacy-assets/` by default; use `-SkipLegacyAssets` to reduce disk use. The converter handles legacy Psych sections, Psych 1.x strumlines, recognizable Psych v2 flat notes, standalone events, timing changes, and audio mapping. Images, sounds, music, fonts, videos, and shaders are copied into active asset paths. It creates a hidden Freeplay level and reports unsupported behavior. The output includes `script-migration-report.json/.md` with per-file callbacks, Psych API calls, imports, and shader uniforms. Character/stage/week JSON, custom note behavior, Lua/Haxe logic, and shader attachment still need a manual V-Slice port.

See [large Psych converter instructions](https://github.com/ddkprime7355/fnf/blob/main/tools/psych_to_vslice_large_README.md).

## Large Codename Engine builds (Windows)

For full multi-gigabyte Windows builds such as Dustin, use [tools/codename_to_vslice.ps1](https://github.com/ddkprime7355/fnf/blob/main/tools/codename_to_vslice.ps1) on Windows PowerShell 7:

```powershell
pwsh -File .\tools\codename_to_vslice.ps1 `
  -InputZip "C:\Users\you\Downloads\dustin-windows.zip" `
  -OutputFolder "C:\Users\you\Desktop\dustin-vslice" `
  -ModFolderInZip "mods/dustin" `
  -PackageZip "C:\Users\you\Desktop\dustin-vslice.zip"
```

The converter reads ZIP entries directly, converts Codename Engine 1.6 charts, song metadata, BPM/time-signature changes, static XML characters and stages, and week XML to V-Slice JSON. It maps song audio and copies image, font, sound, music, video, and shader assets. The output includes `conversion-report.json`.

### What still needs manual porting

Codename Engine Haxe code uses engine-specific APIs and cannot run in V-Slice unchanged. The converter retains source code and unsupported data under `legacy-assets/`, and records custom events and extra strumline notes in the report. Those scripts, custom event handlers, cutscenes, shaders, menu states, and mechanics need to be rewritten against V-Slice APIs before gameplay behavior is complete.

The checked Dustin archive includes 30 charts, 22 static stages, 9 story levels, 146 converted character definitions, and 170 Haxe scripts. Its charts include many additional CPU strumlines and custom events. The produced archive is a V-Slice mod scaffold; test it in the target game and finish the listed logic ports.

## Compatibility notes

- The mobile page is not suitable for the 2 GB Dustin Windows build; browser memory is not enough for reliable ZIP processing on a phone.
- The PowerShell converter handles a Codename mod folder inside a ZIP. Set `-ModFolderInZip` to its internal path.
- Psych Engine charts can contain standalone `events.json`, negative-lane event notes, numeric legacy note-type IDs, mid-song BPM/time-signature changes, and different chart revisions. The mobile converter preserves events and flags where V-Slice cannot reproduce Psych-only behavior.
- V-Slice file formats change over time; verify the resulting mod with the version you intend to play.

## Sources used for conversion behavior

- [Psych Engine Song.hx](https://github.com/ShadowMario/FNF-PsychEngine/blob/main/source/backend/Song.hx): legacy chart normalization, lane ownership, negative-lane event encoding, and note-type indexes.
- [Psych Engine V-Slice exporter](https://github.com/ShadowMario/FNF-PsychEngine/blob/main/source/states/editors/content/VSlice.hx): section timing, BPM changes, camera-focus event export, and V-Slice-compatible event values.
- [Psych v2 SongChart.hx](https://github.com/MeguminBOT/FNF-PsychEngine/blob/master/source/backend/SongChart.hx): flat note fields, strumline indexes, note flags, and section time signatures.
- [Official FNF chart specification](https://github.com/FunkinCrew/Funkin/blob/main/docs/FNFC-SPEC.md): metadata, timing changes, chart paths, voice fallback, and song assets.
- [Official custom-level guide](https://funkincrew.github.io/funkin-modding-docs/02-custom-songs-and-custom-levels/02-03-adding-a-custom-level.html): level JSON and Freeplay discovery.
- [Official LevelData schema](https://github.com/FunkinCrew/Funkin/blob/main/source/funkin/data/story/level/LevelData.hx): the required non-empty title asset and level defaults.

## Android APK

Download and install the latest [Psych → V-Slice Android APK](https://github.com/ddkprime7355/fnf/releases/download/android-apk/PsychToVSlice-debug.apk). Android 8.0+ required. The app converts ZIP archives offline and writes an actionable conversion report into the output. See [Android app guide](android/README.md) for compatibility limits and usage.
