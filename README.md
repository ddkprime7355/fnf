# Psych / Codename Engine → V-Slice converter

## Phone

Open the [mobile Psych Engine converter](https://ddkprime7355.github.io/fnf/), choose a ZIP, and convert in the browser. The selected ZIP stays on the device. This page is intended for normal sized mod archives.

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
- Psych Engine chart conversions remain available through the mobile page.
- V-Slice file formats change over time; verify the resulting mod with the version you intend to play.
