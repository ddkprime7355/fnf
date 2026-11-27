# Psych → V-Slice mobile converter

Мобильная веб-страница для подготовки модов Friday Night Funkin' Psych Engine к импорту в V-Slice. Открой сайт на телефоне, выбери ZIP-архив мода и скачай результат. Файлы обрабатываются локально в браузере.

## Открыть

После включения GitHub Pages: https://ddkprime7355.github.io/fnf/

Если страница пока недоступна, открой **Settings → Pages**, выбери **GitHub Actions** в качестве источника и дождись завершения workflow **Deploy mobile converter to GitHub Pages**.

## Конвертация

Вход: ZIP мода Psych Engine. Выход: ZIP с V-Slice путём `data/songs/<id>/<id>-metadata.json` и `<id>-chart.json`, плюс аудио, если оно лежит в `songs/<имя-песни>/`.

Поддерживаются legacy section charts с `sectionNotes` (включая lane ownership через `mustHitSection`) и распознаваемые Psych 1.x strumline/object charts. Для разных чартов песни создаются группы difficulty в одном V-Slice chart-файле. Отчёт `conversion-report.json` перечисляет распознанные чарты и предупреждения. Остальные исходные файлы по умолчанию сохраняются в `legacy-assets/`.

## Границы автоконвертации

Lua/HScript, кастомные события и механики, characters, stages, story weeks/levels, вокальные дорожки и note types могут требовать ручной адаптации. После конвертации проверь чарт, тайминг BPM, audio и настрой level/week в используемой версии V-Slice. Конвертер не гарантирует, что произвольный Psych-мод станет полностью играбельным автоматически.

ZIP-библиотека загружается с jsDelivr; содержимое выбранного мода не отправляется на сервер.