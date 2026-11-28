package com.ddkprime.psychvslice

import android.content.ContentResolver
import android.net.Uri
import org.json.JSONArray
import org.json.JSONObject
import java.io.*
import java.util.zip.*

internal object PsychConverter {
    private data class Issue(val code: String, val message: String, val fix: String)
    private val issues = mutableListOf<Issue>()
    private val converted = mutableListOf<Pair<String, ByteArray>>()
    private val chartSource = mutableSetOf<String>()
    private val bufferSize = 1024 * 1024

    fun run(resolver: ContentResolver, input: Uri, output: Uri, keepLegacy: Boolean, progress: (String) -> Unit): String {
        issues.clear(); converted.clear(); chartSource.clear()
        val temp = File.createTempFile("psych-mod-", ".zip")
        try {
            resolver.openInputStream(input)?.use { src -> FileOutputStream(temp).use { dst ->
                val buf = ByteArray(bufferSize); var total = 0L; var n: Int
                while (src.read(buf).also { n = it } >= 0) { if (n > 0) { dst.write(buf, 0, n); total += n; if (total % (32L * 1024 * 1024) < bufferSize) progress("Прочитано ${total / 1048576} MiB…") } }
            } } ?: error("Не удалось открыть выбранный ZIP.")
            ZipFile(temp).use { zip ->
                val entries = zip.entries().asSequence().toList()
                val charts = entries.filter { isChartCandidate(it.name) }
                val eventsByFolder = mutableMapOf<String, JSONArray>()
                for (eventEntry in entries.filter { it.name.substringAfterLast('/').equals("events.json", true) }) {
                    try {
                        val eventDoc = JSONObject(zip.getInputStream(eventEntry).bufferedReader(Charsets.UTF_8).use { it.readText() })
                        val eventList = eventDoc.optJSONArray("events") ?: eventDoc.optJSONObject("song")?.optJSONArray("events")
                        if (eventList != null) eventsByFolder[eventEntry.name.substringBeforeLast('/').lowercase()] = eventList
                    } catch (e: Exception) {
                        issues += Issue("INVALID_EVENTS", "${eventEntry.name}: ${e.message}", "Исправьте JSON отдельного файла событий; чарт будет конвертирован без него.")
                    }
                }
                for ((i, entry) in charts.withIndex()) {
                    progress("Анализ чарта ${i + 1}/${charts.size}: ${entry.name}")
                    try {
                        val raw = zip.getInputStream(entry).bufferedReader(Charsets.UTF_8).use { it.readText() }
                        val root = JSONObject(raw)
                        if (root.has("chartVersion")) {
                            issues += Issue("OTHER_ENGINE_CHART", "${entry.name}: обнаружен chartVersion; это не стандартный Psych chart.", "Этот JSON сохранён в legacy-assets. Для Codename Engine используйте отдельный конвертер.")
                            continue
                        }
                        val song = root.optJSONObject("song") ?: root.optJSONObject("metadata")?.let { meta -> JSONObject(raw).apply { keysOf(meta).forEach { put(it, meta.opt(it)) } } } ?: root
                        if (!looksLikePsychChart(root, song)) continue
                        val chart = convertChart(song, entry.name, eventsByFolder[entry.name.substringBeforeLast('/').lowercase()])
                        val id = safeId(song.optString("song").ifBlank { File(entry.name).parentFile?.name ?: "converted-song" })
                        val difficulty = difficulty(entry.name, song)
                        val base = "data/songs/$id/$id-$difficulty-chart.json"
                        converted += base to chart.toString(2).orEmpty().toByteArray(Charsets.UTF_8)
                        chartSource += entry.name
                    } catch (e: Exception) {
                        issues += Issue("INVALID_CHART", "${entry.name}: ${e.message ?: "не удалось разобрать JSON"}", "Откройте исходный JSON и исправьте формат или синтаксическую ошибку.")
                    }
                }
                if (chartSource.isEmpty()) issues += Issue("NO_CHARTS", "JSON-файлы найдены, но их содержимое не соответствует распознанным чартам Psych Engine.", "Поддерживаются legacy-секции notes/sectionNotes и Psych strumLines. Если мод использует другую схему, приложите ZIP или JSON чарта для добавления формата.")
                val sourceFiles = entries.filter {
                    val ext = it.name.substringAfterLast('.', "").lowercase()
                    ext in setOf("lua", "hx", "hxc", "hscript", "frag", "vert") &&
                        !it.name.contains("/psychengine/", true) && !it.name.startsWith("PsychEngine/", true)
                }
                for (entry in sourceFiles) {
                    val ext = entry.name.substringAfterLast('.', "").lowercase()
                    try {
                        val source = zip.getInputStream(entry).bufferedReader(Charsets.UTF_8).use { it.readText() }
                        val callbacks = Regex("(?i)\\bfunction\\s+(on[A-Za-z0-9_]+)\\s*\\(").findAll(source).map { it.groupValues[1] }.distinct().sorted().toList()
                        val apiCalls = Regex("\\b([A-Za-z_][A-Za-z0-9_]*)\\s*\\(").findAll(source).map { it.groupValues[1] }.distinct()
                            .filter { it.matches(Regex("(?i)(getProperty|setProperty|doTween.*|runTimer|makeLua.*|addLua.*|removeLua.*|playAnim|callMethod.*|createInstance|runHaxeCode|startVideo|setObjectCamera|screenCenter)")) }.sorted().toList()
                        val uniforms = if (ext == "frag" || ext == "vert") Regex("(?m)^\\s*uniform\\s+\\w+\\s+(\\w+)").findAll(source).map { it.groupValues[1] }.distinct().sorted().toList() else emptyList()
                        val detail = buildString {
                            append("${entry.name}: ")
                            if (callbacks.isNotEmpty()) append("callbacks=${callbacks.joinToString()}; ")
                            if (apiCalls.isNotEmpty()) append("Psych APIs=${apiCalls.joinToString()}; ")
                            if (uniforms.isNotEmpty()) append("shader uniforms=${uniforms.joinToString()}; ")
                            if (callbacks.isEmpty() && apiCalls.isEmpty() && uniforms.isEmpty()) append("no known callbacks/APIs detected; ")
                            append("исходник сохранён в legacy-assets при включённом сохранении.")
                        }
                        issues += Issue(
                            if (ext == "frag" || ext == "vert") "SHADER_PORT_REVIEW" else "SCRIPT_PORT_REQUIRED",
                            detail,
                            if (ext == "frag" || ext == "vert") "Проверьте GLSL/OpenFL uniforms и подключение эффекта в V-Slice. Файл-копия в shaders/ не подключает эффект автоматически."
                            else "Перепишите поведение как V-Slice .hxc scripted class; callbacks и API Psych Engine не являются совместимыми автоматически."
                        )
                    } catch (e: Exception) {
                        issues += Issue("SOURCE_ANALYSIS_FAILED", "${entry.name}: не удалось проанализировать исходник: ${e.message}", "Исходник сохранён в legacy-assets; проверьте кодировку и формат вручную.")
                    }
                }
                for (entry in entries.filter { it.name.lowercase().endsWith(".json") && it.name !in chartSource }) {
                    val normalized = entry.name.lowercase()
                    val dataKind = when {
                        normalized.contains("/characters/") || normalized.startsWith("characters/") -> "character"
                        normalized.contains("/stages/") || normalized.startsWith("stages/") -> "stage"
                        normalized.contains("/weeks/") || normalized.startsWith("weeks/") -> "week/story"
                        normalized.contains("/custom_notetypes/") || normalized.contains("/notetypes/") -> "custom note type"
                        normalized.contains("/custom_events/") -> "custom event"
                        else -> null
                    }
                    if (dataKind != null) issues += Issue("DATA_DEFINITION_PORT_REQUIRED", "${entry.name}: Psych ${dataKind} definition was preserved but not translated.", "Convert this definition to the corresponding V-Slice character, stage, level, NoteKind, or SongEvent data and script class.")
                }
                val chartNames = chartSource.toSet()
                val written = mutableSetOf<String>()
                resolver.openOutputStream(output)?.use { rawOut ->
                    ZipOutputStream(BufferedOutputStream(rawOut, bufferSize)).use { out ->
                        val songs = converted.groupBy { it.first.substringAfter("data/songs/").substringBefore('/') }
                        for ((id, files) in songs) {
                            val hasInstOgg = entries.any { entry ->
                                val p = entry.name.lowercase()
                                val songFolder = "songs/$id/"
                                (p.startsWith(songFolder) || p.contains("/$songFolder")) && p.substringAfterLast('/') == "inst.ogg"
                            }
                            if (!hasInstOgg) {
                                val hasOtherInst = entries.any { entry ->
                                    val p = entry.name.lowercase()
                                    val songFolder = "songs/$id/"
                                    (p.startsWith(songFolder) || p.contains("/$songFolder")) && Regex("inst(?:-[a-z0-9_-]+)?\\.(mp3|wav|flac)$").containsMatchIn(p.substringAfterLast('/'))
                                }
                                issues += Issue("MISSING_INST_OGG", "$id: required V-Slice Inst.ogg was not found.", if (hasOtherInst) "Only another instrumental format was found. Encode the correct source track as OGG Vorbis Inst.ogg." else "Find the correct instrumental track and add it as songs/$id/Inst.ogg.")
                            }
                            val difficulties = JSONObject()
                            var events = JSONArray()
                            var changes = JSONArray()
                            var speed = 1.0
                            for ((path, bytes) in files) {
                                val sourceChart = JSONObject(bytes.toString(Charsets.UTF_8))
                                val diff = path.substringAfter("/$id-").removeSuffix("-chart.json")
                                if (difficulties.has(diff)) issues += Issue("DUPLICATE_DIFFICULTY", "$id has more than one chart for difficulty '$diff'.", "Choose which duplicate chart should be kept and remove or rename the other source chart.")
                                difficulties.put(diff, sourceChart.optJSONArray("notes") ?: JSONArray())
                                val sourceEvents = sourceChart.optJSONArray("events") ?: JSONArray()
                                val sourceChanges = sourceChart.optJSONArray("timeChanges") ?: JSONArray()
                                if (events.length() > 0 && sourceEvents.length() > 0 && events.toString() != sourceEvents.toString())
                                    issues += Issue("DIFFICULTY_EVENTS_DIFFER", "$id: event lists differ between difficulties; V-Slice stores shared events per variation.", "Split the differing charts into V-Slice song variations and their matching metadata/chart files.")
                                if (changes.length() > 0 && sourceChanges.length() > 0 && changes.toString() != sourceChanges.toString())
                                    issues += Issue("DIFFICULTY_TIMING_DIFFER", "$id: BPM/time signature differs between difficulties.", "V-Slice timing changes are shared in metadata; separate the charts into variations if their timing must differ.")
                                if (sourceEvents.length() > 0) events = sourceEvents
                                if (sourceChanges.length() > 0) changes = sourceChanges
                                speed = sourceChart.optDouble("scrollSpeed", speed)
                            }
                            val chart = JSONObject().put("version", "2.0.0")
                                .put("scrollSpeed", JSONObject().put("default", speed))
                                .put("notes", difficulties).put("events", events).put("generatedBy", "PsychToVSlice Android")
                            putBytes(out, "data/songs/$id/$id-chart.json", chart.toString(2).orEmpty().toByteArray(Charsets.UTF_8), written)
                            val metadata = JSONObject().put("version", "2.2.4").put("songName", id)
                                .put("artist", "Unknown").put("charter", "Unknown").put("timeFormat", "ms")
                                .put("timeChanges", changes).put("offsets", JSONObject().put("instrumental", 0).put("altInstrumentals", JSONObject()).put("vocals", JSONObject()).put("altVocals", JSONObject()))
                                .put("looped", false).put("playData", JSONObject().put("songVariations", JSONArray())
                                    .put("difficulties", JSONArray(files.map { it.first.substringAfter("/$id-").removeSuffix("-chart.json") }))
                                    .put("characters", JSONObject().put("player", "bf").put("opponent", "dad").put("girlfriend", "gf").put("instrumental", "").put("altInstrumentals", JSONArray()))
                                    .put("stage", "mainStage").put("noteStyle", "funkin").put("ratings", JSONObject()).put("previewStart", 0).put("previewEnd", 15000))
                            putBytes(out, "data/songs/$id/$id-metadata.json", metadata.toString(2).orEmpty().toByteArray(Charsets.UTF_8), written)
                        }
                        val songIds = JSONArray(songs.keys.toList())
                        val level = JSONObject().put("version", "1.0.0").put("name", "Converted Songs").put("titleAsset", "storymenu/titles/converted-songs")
                            .put("background", "#5145A5").put("songs", songIds).put("visible", false).put("props", JSONArray())
                        putBytes(out, "data/levels/converted-songs.json", level.toString(2).orEmpty().toByteArray(Charsets.UTF_8), written)
                        val png = android.util.Base64.decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/9ioAAAAASUVORK5CYII=", android.util.Base64.DEFAULT)
                        putBytes(out, "images/storymenu/titles/converted-songs.png", png, written)
                        for (entry in entries) {
                            if (entry.isDirectory || entry.name in chartNames || entry.name.startsWith("/") || entry.name.split('/').contains("..")) {
                                if (!entry.isDirectory && (entry.name.startsWith("/") || entry.name.split('/').contains("..")))
                                    issues += Issue("UNSAFE_PATH", "Пропущен небезопасный путь: ${entry.name}", "Переупакуйте ZIP с относительными путями без ..")
                                continue
                            }
                            val name = if (keepLegacy) "legacy-assets/" + entry.name else mapAsset(entry.name) ?: continue
                            if (name in written) continue
                            try { zip.getInputStream(entry).use { src -> out.putNextEntry(ZipEntry(name)); src.copyTo(out, bufferSize); out.closeEntry(); written += name } }
                            catch (e: Exception) { issues += Issue("ASSET_COPY_FAILED", "Не удалось скопировать ${entry.name}: ${e.message}", "Проверьте целостность исходного файла; остальные файлы продолжат конвертироваться.") }
                        }
                        putBytes(out, "conversion-report.json", reportJson().toString(2).toByteArray(Charsets.UTF_8), written)
                        putBytes(out, "CONVERSION-REPORT.txt", reportText().toByteArray(Charsets.UTF_8), written)
                    }
                } ?: error("Не удалось записать выбранный ZIP.")
                return reportText() + "\n\nВыходные файлов: ${written.size}; чартов: ${converted.size}."
            }
        } finally { temp.delete() }
    }

    private fun isChartCandidate(path: String): Boolean {
        val p = path.lowercase()
        if (!p.endsWith(".json") || p.substringAfterLast('/') == "events.json") return false
        val parts = p.split('/')
        if (parts.any { it in setOf("weeks", "characters", "stages", "levels", "images", "data-characters") }) return false
        return true // Chart recognition is based on JSON contents, not mod-specific folder conventions.
    }

    private fun looksLikePsychChart(root: JSONObject, song: JSONObject): Boolean {
        if (root.has("chartVersion")) return false
        val sections = song.optJSONArray("notes") ?: song.optJSONArray("sections")
        if (sections != null) for (i in 0 until sections.length()) {
            val section = sections.optJSONObject(i) ?: continue
            if (section.has("sectionNotes") || section.has("mustHitSection") || section.has("sectionBeats")) return true
        }
        val lines = song.optJSONArray("strumLines") ?: song.optJSONArray("strumlines")
        if (lines != null) {
            val notes = song.optJSONArray("notes") ?: song.optJSONArray("noteData")
            if (notes != null && notes.length() > 0) return true
            if ((0 until lines.length()).any { (lines.optJSONObject(it)?.optJSONArray("notes")?.length() ?: 0) > 0 }) return true
        }
        val flat = song.optJSONArray("noteData")
        if (flat != null && flat.length() > 0) return true
        return false
    }

    private fun convertChart(song: JSONObject, source: String, extraEvents: JSONArray? = null): JSONObject {
        val notes = JSONArray(); val events = JSONArray()
        val bpm = song.optDouble("bpm", 100.0).takeIf { it > 0 } ?: 100.0
        val changes = JSONArray().put(JSONObject().put("t", 0).put("bpm", bpm).put("n", 4).put("d", 4).put("bt", JSONArray(listOf(4,4,4,4))))
        appendPsychEvents(song.optJSONArray("events"), events, changes)
        appendPsychEvents(extraEvents, events, changes)
        val sections = song.optJSONArray("notes") ?: song.optJSONArray("sections")
        var sectionTime = 0.0; var currentBpm = bpm; var lastMustHit = false
        if (sections != null) for (i in 0 until sections.length()) {
            val sec = sections.optJSONObject(i) ?: continue
            val localBpm = sec.optDouble("bpm", currentBpm)
            if (sec.optBoolean("changeBPM") && localBpm > 0 && localBpm != currentBpm) {
                currentBpm = localBpm
                changes.put(JSONObject().put("t", sectionTime).put("bpm", currentBpm).put("n", 4).put("d", 4).put("bt", JSONArray(listOf(4,4,4,4))))
            }
            val mustHit = sec.optBoolean("mustHitSection", lastMustHit)
            if (mustHit != lastMustHit) events.put(JSONObject().put("t", sectionTime).put("e", "FocusCamera").put("v", JSONObject().put("char", if (mustHit) 0 else 1)))
            lastMustHit = mustHit
            if (sec.optBoolean("gfSection")) issues += Issue("GF_SECTION", "$source: GF section needs manual camera/character review.", "Map GF sections to the V-Slice character/camera setup.")
            val arr = sec.optJSONArray("sectionNotes") ?: sec.optJSONArray("notes") ?: JSONArray()
            for (j in 0 until arr.length()) {
                val note = arr.optJSONArray(j) ?: continue
                if (note.length() < 2) continue
                val time = note.optDouble(0); val lane = note.optInt(1)
                if (lane < 0) {
                    events.put(JSONObject().put("t", time).put("e", note.optString(2, "Unknown Event")).put("v", JSONObject().put("value1", note.optString(3)).put("value2", note.optString(4))))
                    issues += Issue("NEGATIVE_LANE_EVENT", "$source: отрицательная дорожка преобразована в событие.", "Проверьте имя и параметры события в V-Slice.")
                    continue
                }
                val player = if (lane >= 4) !mustHit else mustHit
                val row = JSONObject().put("t", time).put("d", (lane % 4) + if (player) 0 else 4)
                val sustain = note.optDouble(2, 0.0); if (sustain > 0) row.put("l", sustain)
                val kind = note.opt(3)
                if (kind is String && kind != "normal") row.put("k", kind)
                else if (kind is Number && kind.toInt() > 0) issues += Issue("NUMERIC_NOTE_TYPE", "$source: числовой note type ${kind} требует сверки.", "Сопоставьте noteTypes из Psych с поддерживаемыми типами V-Slice.")
                notes.put(row)
            }
            val beats = sec.optDouble("sectionBeats", sec.optDouble("lengthInSteps", 16.0) / 4.0).takeIf { it > 0 } ?: 4.0
            sectionTime += 60000.0 / currentBpm * beats
        }
        val lines = song.optJSONArray("strumLines") ?: song.optJSONArray("strumlines")
        val flat = song.optJSONArray("notes") ?: song.optJSONArray("noteData")
        if (lines != null && flat != null) {
            for (i in 0 until flat.length()) {
                val note = flat.optJSONObject(i) ?: continue
                val lineIndex = note.optInt("s", note.optInt("strumLine", 0))
                val line = lines.optJSONObject(lineIndex) ?: JSONObject()
                val lineType = line.opt("type")
                val player = if (lineType is Number) lineType.toInt() == 1 else line.optBoolean("isPlayer", false)
                val lane = note.optInt("d", note.optInt("data", note.optInt("direction", 0)))
                val row = JSONObject().put("t", note.optDouble("t", note.optDouble("time", 0.0)))
                    .put("d", ((lane % 4 + 4) % 4) + if (player) 0 else 4)
                val sustain = note.optDouble("l", note.optDouble("length", note.optDouble("sLen", 0.0)))
                if (sustain > 0) row.put("l", sustain)
                val kind = note.optString("k", note.optString("type", ""))
                if (kind.isNotBlank() && kind != "normal") row.put("k", kind)
                if (note.optBoolean("g") && note.optBoolean("a")) issues += Issue("GF_ALT_FLAGS", "$source: нота одновременно отмечена GF и alt animation.", "Проверьте вручную; V-Slice получил тип ноты GF Sing.")
                else if (note.optBoolean("g")) row.put("k", "GF Sing")
                else if (note.optBoolean("a") && kind.isBlank()) row.put("k", "Alt Animation")
                notes.put(row)
                if (line.optInt("keyCount", 4) > 4) issues += Issue("KEYCOUNT_OVER_4", "$source: strumLine содержит больше четырёх клавиш.", "Проверьте перенос дорожек: текущая схема сводит её к четырём направлениям.")
                if (lineIndex > 1) issues += Issue("EXTRA_STRUMLINE", "$source: дополнительные strumLines сведены к стороне соперника.", "Настройте дополнительную линию вручную в V-Slice.")
            }
        } else if (lines != null || song.has("noteData")) {
            issues += Issue("MODERN_CHART_UNRECOGNIZED", "$source: современный формат найден, но схема нот не распознана.", "Проверьте поля strumLines/notes в исходном JSON и сообщите их в отчёте.")
        }
        if (notes.length() == 0) issues += Issue("EMPTY_CHART", "$source: не извлечено ни одной ноты.", "Проверьте структуру секций или современный формат strumLines.")
        return JSONObject().put("version", "2.2.4").put("scrollSpeed", song.optDouble("speed", 1.0))
            .put("events", events).put("notes", notes).put("generatedBy", "PsychToVSlice Android")
            .put("timeChanges", changes)
    }

    private fun reportJson() = JSONObject().put("tool", "PsychToVSlice Android").put("issues", JSONArray().apply {
        issues.distinctBy { it.code + it.message }.forEach { put(JSONObject().put("code", it.code).put("message", it.message).put("suggestedFix", it.fix)) }
    }).put("convertedCharts", converted.size)
    private fun reportText(): String = buildString {
        appendLine("Psych Engine → V-Slice: отчёт конвертации")
        appendLine("Чартов преобразовано: ${converted.size}")
        if (issues.isEmpty()) appendLine("Предупреждений не найдено. Проверьте результат в игре.")
        issues.distinctBy { it.code + it.message }.forEach { appendLine("\n[${it.code}] ${it.message}\nИсправление: ${it.fix}") }
        appendLine("\nВажно: скрипты, кастомные игровые механики и неизвестные расширения не переводятся автоматически. Проверьте их вручную.")
    }
    private fun appendPsychEvents(source: JSONArray?, output: JSONArray, changes: JSONArray) {
        if (source == null) return
        for (i in 0 until source.length()) {
            val item = source.opt(i)
            if (item is JSONArray) {
                val time = item.optDouble(0, 0.0)
                val actions = item.optJSONArray(1) ?: continue
                for (j in 0 until actions.length()) {
                    val action = actions.optJSONArray(j) ?: continue
                    val name = action.optString(0, "Unknown Event")
                    val value1 = action.optString(1, "")
                    val value2 = action.optString(2, "")
                    val bpm = value1.toDoubleOrNull()
                    if (name.equals("BPM Change", true) && bpm != null && bpm > 0) {
                        changes.put(JSONObject().put("t", time).put("bpm", bpm).put("n", 4).put("d", 4).put("bt", JSONArray(listOf(4,4,4,4))))
                    } else appendMappedPsychEvent(name, time, value1, value2, output)
                }
            } else if (item is JSONObject) {
                val time = item.optDouble("t", item.optDouble("time", 0.0))
                val name = item.optString("e", item.optString("name", "Unknown Event"))
                val rawValues = item.opt("v") ?: item.opt("values")
                val values = when (rawValues) {
                    is JSONObject -> rawValues
                    is JSONArray -> JSONObject().put("value1", rawValues.optString(0, "")).put("value2", rawValues.optString(1, ""))
                    else -> JSONObject()
                }
                val bpmValue = values.optString("value1", "").toDoubleOrNull()
                if (name.equals("BPM Change", true) && bpmValue != null && bpmValue > 0) {
                    changes.put(JSONObject().put("t", time).put("bpm", bpmValue).put("n", 4).put("d", 4).put("bt", JSONArray(listOf(4,4,4,4))))
                } else appendMappedPsychEvent(name, time, values.optString("value1", ""), values.optString("value2", ""), output)
            }
        }
    }

    /**
     * Convert only Psych events with a direct V-Slice equivalent. Unknown event data is
     * retained verbatim as a named event and reported so a scripted SongEvent can be added.
     */
    private fun appendMappedPsychEvent(name: String, time: Double, value1: String, value2: String, output: JSONArray) {
        when (name.trim().lowercase()) {
            "play animation" -> {
                val target = when (value2.trim().lowercase()) {
                    "bf", "boyfriend", "player" -> "boyfriend"
                    "dad", "opponent" -> "dad"
                    "gf", "girlfriend" -> "girlfriend"
                    else -> value2.trim().ifBlank { "boyfriend" }
                }
                output.put(JSONObject().put("t", time).put("e", "PlayAnimation")
                    .put("v", JSONObject().put("anim", value1).put("target", target).put("force", false)))
            }
            "camera follow pos" -> {
                val x = value1.trim().toDoubleOrNull()
                val y = value2.trim().toDoubleOrNull()
                if (x != null && y != null && x.isFinite() && y.isFinite()) {
                    output.put(JSONObject().put("t", time).put("e", "FocusCamera")
                        .put("v", JSONObject().put("char", -1).put("x", x).put("y", y).put("ease", "INSTANT")))
                } else {
                    output.put(JSONObject().put("t", time).put("e", name)
                        .put("v", JSONObject().put("value1", value1).put("value2", value2)))
                    issues += Issue("CAMERA_FOLLOW_RESET_UNMAPPED", "Psych 'Camera Follow Pos' at ${time} ms has empty/non-numeric coordinates; its reset-to-character behavior cannot be inferred safely.", "Set explicit x/y camera coordinates or create a V-Slice FocusCamera event targeting Player/Opponent/Girlfriend.")
                }
            }
            else -> {
                output.put(JSONObject().put("t", time).put("e", name)
                    .put("v", JSONObject().put("value1", value1).put("value2", value2)))
                issues += Issue("SONG_EVENT_PORT_REQUIRED", "Psych event '${name}' at ${time} ms was preserved without behavior translation.", "Check whether V-Slice has a built-in equivalent; otherwise implement a ScriptedSongEvent .hxc and map this event's value1/value2 fields.")
            }
        }
    }

    private fun afterFolder(path: String, folder: String): String? {
        val parts = path.split('/')
        val index = parts.indexOfFirst { it.equals(folder, true) }
        return if (index >= 0 && index + 1 < parts.size) parts.drop(index + 1).joinToString("/") else null
    }

    private fun mapAsset(path: String): String? {
        val p = path.replace('\\','/').removePrefix("./")
        val low = p.lowercase()
        return when {
            (low.startsWith("songs/") || low.contains("/songs/")) && Regex("\\.(ogg|mp3|wav|flac)$").containsMatchIn(low) -> afterFolder(p, "songs")?.let { "songs/$it" }
            (low.startsWith("images/") || low.contains("/images/")) && (low.endsWith(".png") || low.endsWith(".xml") || low.endsWith(".txt")) -> afterFolder(p, "images")?.let { "images/$it" }
            (low.startsWith("music/") || low.contains("/music/")) && Regex("\\.(ogg|mp3|wav)$").containsMatchIn(low) -> afterFolder(p, "music")?.let { "music/$it" }
            (low.startsWith("sounds/") || low.contains("/sounds/")) && Regex("\\.(ogg|mp3|wav)$").containsMatchIn(low) -> afterFolder(p, "sounds")?.let { "sounds/$it" }
            (low.startsWith("fonts/") || low.contains("/fonts/")) && Regex("\\.(ttf|otf|fnt)$").containsMatchIn(low) -> afterFolder(p, "fonts")?.let { "fonts/$it" }
            (low.startsWith("videos/") || low.contains("/videos/")) && Regex("\\.(mp4|webm|ogv)$").containsMatchIn(low) -> afterFolder(p, "videos")?.let { "videos/$it" }
            (low.startsWith("shaders/") || low.contains("/shaders/")) && (low.endsWith(".frag") || low.endsWith(".vert")) -> afterFolder(p, "shaders")?.let { "shaders/$it" }
            else -> null
        }
    }
    private fun putBytes(out: ZipOutputStream, name: String, bytes: ByteArray, written: MutableSet<String>) {
        if (!written.add(name)) return
        out.putNextEntry(ZipEntry(name)); out.write(bytes); out.closeEntry()
    }
    private fun safeId(s: String) = s.lowercase().replace(Regex("[^a-z0-9_-]+"), "-").trim('-').ifBlank { "converted-song" }
    private fun difficulty(path: String, song: JSONObject): String {
        val match = Regex("(?i)(easy|normal|hard|erect|nightmare)").find(path.substringAfterLast('/'))?.value
        return safeId(match ?: song.optString("difficultyName").ifBlank { "normal" })
    }
    private fun keysOf(obj: JSONObject) = obj.keys().asSequence().toList()
}
