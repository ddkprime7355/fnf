# Psych Engine → V-Slice converter

## Полноценный конвертер

Основной Android-конвертер теперь использует интегрированный [V-Converter](https://github.com/VConverterCrew/V-Converter/tree/b1e750dc9f66ec2ec0e1e07642b8b5942d3a4781) — открытый Kotlin-проект под MIT. Он работает с целыми модами и отдельными элементами: чартами, персонажами, сценами, неделями, Lua/HScript, нотами, событиями и ресурсами. Для Lua-скриптов генерируются V-Slice `.hxc` классы; несовместимые вызовы попадают в отчёт вместо того, чтобы скрываться.

[Скачать Android APK](https://github.com/ddkprime7355/fnf/releases/download/android-apk/VConverter-Universal.apk) · [Закреплённый исходный проект V-Converter](https://github.com/VConverterCrew/V-Converter/tree/b1e750dc9f66ec2ec0e1e07642b8b5942d3a4781)

APK собирается GitHub Actions из исходников в `full-converter/`. Требуется Android 8.0+; текущая сборка рассчитана на arm64. Код и уведомление MIT-лицензии сохранены в этой папке. Даже расширенный конвертер сообщает о случаях, где поведение исходного движка нельзя воспроизвести автоматически: проверьте отчёт и результат в V-Slice.

## Дополнительные инструменты

- [Потоковый конвертер больших Psych ZIP](tools/psych_to_vslice_large_README.md) для Windows PowerShell 7; подходит для архивов в гигабайты и сохраняет исходники в `legacy-assets/`.
- [Конвертер Codename Engine](tools/codename_to_vslice.ps1) для больших архивов Dustin/Codename.
- Старая облегчённая Android-версия находится в `android/`; основной APK теперь собирается из `full-converter/`.

Переносимый V-Converter поддерживает также Windows, Linux, macOS и браузер. Инструкции и ограничения перечислены в [README V-Converter](https://github.com/VConverterCrew/V-Converter/blob/b1e750dc9f66ec2ec0e1e07642b8b5942d3a4781/README.md).

## Источники форматов

- [FNF V-Slice source](https://github.com/FunkinCrew/Funkin)
- [Psych Engine source](https://github.com/ShadowMario/FNF-PsychEngine)
- [Upstream V-Converter и MIT License](https://github.com/VConverterCrew/V-Converter/tree/b1e750dc9f66ec2ec0e1e07642b8b5942d3a4781)

