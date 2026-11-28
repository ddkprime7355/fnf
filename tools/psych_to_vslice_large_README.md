# Большой Psych ZIP → V-Slice

Этот PowerShell 7 конвертер рассчитан на большие Psych Engine ZIP-моды. Он читает входной архив по записям и копирует бинарные файлы потоками, не загружая мод целиком в оперативную память.

## Запуск в Windows

Скачайте `tools/psych_to_vslice_large.ps1` из репозитория и выполните в PowerShell 7:

```powershell
pwsh -File .\tools\psych_to_vslice_large.ps1 `
  -InputZip "C:\Mods\large-psych-mod.zip" `
  -OutputFolder "C:\Mods\large-psych-vslice" `
  -PackageZip "C:\Mods\large-psych-vslice.zip"
```

Архивный корень определяется автоматически по Psych-чартам. Если ZIP содержит несколько модов или полную сборку игры, задайте корень явно:

```powershell
-ModRootInZip "mods\my-mod"
```

Вход должен быть ZIP. Папка результата не должна существовать заранее. Для готовой папки без исходной копии добавьте `-SkipLegacyAssets`; это уменьшит расход диска, но исключит оригинальные файлы и скрипты из результата. Если создавать и папку, и ZIP, нужно место для обеих копий.

## Что конвертируется

- Psych section charts с `sectionNotes`, включая lane ownership, sustain, старые числовые note types, отрицательные lanes-события и FocusCamera при смене стороны секции.
- Psych 1.x `strumLines` и распознаваемые Psych v2 плоские ноты с `strumlines`, индексом линии и секциями времени.
- BPM/time-signature changes, inline events и отдельные `events.json`; `Play Animation` и `Camera Follow Pos` с явными координатами переводятся в V-Slice `PlayAnimation`/`FocusCamera`.
- Песенные `Inst`/`Voices` копируются в активные V-Slice `songs/<id>/`; изображения, звуки, музыка, шрифты, видео и шейдеры копируются в одноимённые активные asset-папки.
- Остальные оригиналы сохраняются под `legacy-assets/`.
- Создаётся скрытый Story Mode level, чтобы песни были доступны в Freeplay.
- `conversion-report.json` содержит счётчики, предупреждения, неподдержанные файлы и ссылки на использованные спецификации.
- `script-migration-report.json/.md` перечисляет каждый Lua/Haxe/HScript/shader файл, callbacks, найденные Psych API, imports и uniforms. Скрипты сохраняются, но несовместимые runtime API отмечаются для ручного порта.

## Что проверить вручную

V-Slice требует OGG Vorbis `Inst.ogg`; если исходник содержит другой формат или только вариационный инструментал, отчёт предупредит. Пустой `Camera Follow Pos` (сброс слежения), неизвестные/custom events, Lua/HScript, custom note types, character/stage/week JSON, изменения скорости/клавиш и отличия таймингов между сложностями требуют проверки или ручного порта. Отчёт перечисляет неподдержанные события и скриптовые вызовы. Исходники сохранены для ручного порта. Откройте результат в целевой версии FNF и проверьте чарт, level, аудио и ресурсы.

Этот файл не конвертирует Codename Engine чарт-формат. Для сборок вроде Dustin используйте `tools/codename_to_vslice.ps1`.

## Первичные источники

- [Psych Engine Song.hx](https://github.com/ShadowMario/FNF-PsychEngine/blob/main/source/backend/Song.hx) — legacy lane mapping, negative-lane events и note-type indexes.
- [Psych Engine V-Slice exporter](https://github.com/ShadowMario/FNF-PsychEngine/blob/main/source/states/editors/content/VSlice.hx) — BPM, FocusCamera и формат событий.
- [Psych v2 SongChart.hx](https://github.com/MeguminBOT/FNF-PsychEngine/blob/master/source/backend/SongChart.hx) — `strumlines`, flat note fields и section timing.
- [FNF FNFC specification](https://github.com/FunkinCrew/Funkin/blob/main/docs/FNFC-SPEC.md) — песенные файлы, OGG instrumental и V-Slice metadata.
- [FNF LevelData schema](https://github.com/FunkinCrew/Funkin/blob/main/source/funkin/data/story/level/LevelData.hx) — обязательный непустой `titleAsset`.

