/* Psych Engine chart and asset converter for V-Slice/Polymod. */
(() => {
  'use strict';

  const VERSION = '2.1.0';
  const $ = (selector) => document.querySelector(selector);
  const input = $('#archive');
  const run = $('#go');
  const status = $('#status');
  const progress = $('#progress');
  let selected;

  const clean = (value) => String(value || '').normalize('NFKD').toLowerCase()
    .replace(/[^a-z0-9_-]+/g, '-').replace(/^-+|-+$/g, '') || 'converted-song';
  const num = (value, fallback = 0) => Number.isFinite(Number(value)) ? Number(value) : fallback;
  const text = (value, fallback = '') => value == null ? fallback : String(value);
  const json = (value) => JSON.stringify(value, null, 2);
  const baseName = (path) => path.split('/').pop().replace(/\.json$/i, '');
  const safeZipPath = (path) => {
    const parts = String(path).replace(/\\/g, '/').split('/').filter((part) => part && part !== '.' && part !== '..');
    return parts.some((part) => part.includes(':')) ? '' : parts.join('/');
  };

  function parseChart(doc) {
    if (!doc || typeof doc !== 'object') return null;
    const song = doc.metadata && typeof doc.metadata === 'object' ? { ...doc.metadata, ...doc } : (doc.song && typeof doc.song === 'object' ? doc.song : doc);
    if (Array.isArray(song.notes) && song.notes.some((s) => s && Array.isArray(s.sectionNotes))) return { song, format: 'legacy' };
    if (Array.isArray(song.sections) && song.sections.some((s) => s && (Array.isArray(s.sectionNotes) || Array.isArray(s.notes)))) return { song, format: 'sections' };
    if (Array.isArray(song.strumLines) || Array.isArray(song.strumlines) || Array.isArray(song.noteData) || Array.isArray(song.notes)) return { song, format: 'modern' };
    return null;
  }

  function eventsFrom(source) {
    const result = [];
    const valuesOf = (values) => Array.isArray(values)
      ? { value1: values[0] ?? '', value2: values[1] ?? '' }
      : (values && typeof values === 'object' ? values : { value1: values ?? '', value2: '' });
    for (const event of source || []) {
      if (Array.isArray(event)) {
        const time = num(event[0]);
        for (const item of (Array.isArray(event[1]) ? event[1] : [])) {
          if (Array.isArray(item) && item.length) result.push({ t: time, e: text(item[0]), v: { value1: text(item[1]), value2: text(item[2]) } });
        }
      } else if (event && typeof event === 'object') {
        result.push({ t: num(event.t ?? event.time), e: text(event.e ?? event.name), v: valuesOf(event.v ?? event.values) });
      }
    }
    return result.sort((a, b) => a.t - b.t);
  }

  function convertChart(song, format, difficulty) {
    const notes = [];
    const changes = [{ t: 0, bpm: num(song.bpm, 100) || 100, n: 4, d: 4, bt: [4, 4, 4, 4] }];
    const warnings = [];
    const events = eventsFrom(song.events);
    const typeNames = ['', 'Alt Animation', 'Hey!', 'Hurt Note', 'GF Sing', 'No Animation'];
    const noteKind = (value) => typeof value === 'number' ? text(song.noteTypes?.[value] ?? typeNames[value], '') : text(value, '');
    const signature = Array.isArray(song.timeSignature) ? song.timeSignature : [4, 4];
    changes[0].n = Math.max(1, num(signature[0], 4));
    changes[0].d = Math.max(1, num(signature[1], 4));
    const addNote = (time, laneValue, player, length, kind) => {
      const lane = Math.trunc(num(laneValue));
      notes.push({ t: num(time), d: ((lane % 4) + 4) % 4 + (player ? 0 : 4), ...(num(length) > 0 ? { l: num(length) } : {}), ...(noteKind(kind) && noteKind(kind) !== 'normal' ? { k: noteKind(kind) } : {}) });
    };
    if (format === 'legacy' || format === 'sections') {
      let sectionTime = 0;
      let currentBpm = num(song.bpm, 100) || 100;
      let lastMustHit = false;
      const sections = song.notes || song.sections || [];
      for (const section of sections) {
        if (!section || typeof section !== 'object') continue;
        if (section.changeBPM && num(section.bpm) > 0) {
          currentBpm = num(section.bpm);
          changes.push({ t: sectionTime, bpm: currentBpm, n: 4, d: 4, bt: [4, 4, 4, 4] });
        }
        const sectionBeats = num(section.sectionBeats ?? section.beats, num(section.lengthInSteps, 16) / 4) || 4;
        const denominator = Math.max(1, num(section.sectionDenominator ?? section.denominator, 4));
        if (section.changeTimeSignature || denominator !== 4) changes.push({ t: sectionTime, bpm: currentBpm, n: Math.round(sectionBeats), d: denominator, bt: [4, 4, 4, 4] });
        if (section.gfSection) warnings.push('GF section обнаружен; проверьте направление камеры и ноты Girlfriend вручную.');
        if (section.altAnim) warnings.push('Секция включает altAnim; специальная анимация не привязана автоматически ко всем её нотам.');
        if (section.changeScrollSpeed) warnings.push('Изменение scroll speed в секции сохранено только в исходном JSON.');
        if (!!section.mustHitSection !== lastMustHit) {
          events.push({ t: sectionTime, e: 'FocusCamera', v: { char: section.mustHitSection ? 0 : 1 } });
          lastMustHit = !!section.mustHitSection;
        }
        for (const note of (section.sectionNotes || section.notes || [])) {
          if (Array.isArray(note) && note.length >= 2) {
            const lane = Math.trunc(num(note[1]));
            // Psych stores legacy events as notes with a negative lane; Song.convert moves them to events.
            if (lane < 0) {
              events.push({ t: num(note[0]), e: text(note[2]), v: { value1: text(note[3]), value2: text(note[4]) } });
              continue;
            }
            const player = lane >= 4 ? !section.mustHitSection : !!section.mustHitSection;
            addNote(note[0], lane, player, note[2], note[3]);
          } else if (note && typeof note === 'object') {
            const lane = Math.trunc(num(note.data ?? note.id ?? note.direction ?? note.d));
            const player = note.mustHit ?? note.isPlayer ?? section.mustHitSection ?? true;
            addNote(note.time ?? note.t, lane, player, note.length ?? note.sLen ?? note.l, note.type ?? note.kind ?? note.k);
          }
        }
        sectionTime += 60000 / currentBpm * sectionBeats * (4 / denominator);
      }
    } else if (Array.isArray(song.strumLines) || Array.isArray(song.strumlines)) {
      const lines = song.strumLines || song.strumlines;
      // psych_v2 stores absolute notes separately and points each note at a strumline via `s`.
      const flatNotes = Array.isArray(song.notes) && song.notes.some((note) => note && typeof note === 'object' && ('s' in note || 'strumLine' in note));
      if (flatNotes) {
        for (const note of song.notes) {
          const line = lines[Math.trunc(num(note.s ?? note.strumLine))] || {};
          const player = num(line.type, -1) === 1 || (line.type == null && line.isPlayer === true);
          if (num(line.keyCount, 4) > 4) warnings.push('Обнаружена линия больше четырёх клавиш; дорожки сверх стандартного формата V-Slice требуют ручной раскладки.');
          if (num(note.s ?? note.strumLine) > 1) warnings.push('В чарте есть ноты на дополнительной линии; V-Slice получает их как сторону противника.');
          let kind = note.k ?? note.type;
          if (note.g === true && !kind) kind = 'GF Sing';
          else if (note.a === true && !kind) kind = 'Alt Animation';
          if (note.g === true && note.a === true && !note.k) warnings.push('Одна нота помечена и GF Sing, и Alt Animation; сохранён только GF Sing.');
          addNote(note.t ?? note.time, note.d ?? note.data, player, note.l ?? note.length, kind);
        }
        let sectionTime = 0;
        let currentBpm = num(song.bpm, 100) || 100;
        for (const section of song.sections || []) {
          const bpm = num(section.bpm, currentBpm) || currentBpm;
          const bpmChanged = !!section.changeBPM || Math.abs(bpm - currentBpm) > 0.0001;
          if (bpmChanged) currentBpm = bpm;
          const timeSignature = Array.isArray(section.timeSignature) ? section.timeSignature : [];
          const beats = num(section.beats ?? timeSignature[0], 4) || 4;
          const denominator = Math.max(1, num(section.denominator ?? timeSignature[1], 4));
          if (bpmChanged || section.changeTimeSignature || denominator !== 4 || beats !== 4) {
            changes.push({ t: sectionTime, bpm: currentBpm, n: Math.round(beats), d: Math.round(denominator), bt: [4, 4, 4, 4] });
          }
          sectionTime += 60000 / currentBpm * beats * (4 / denominator);
          if (section.changeSpeed || section.changeScrollVelocity || section.changeKeyCount) warnings.push('Секция содержит изменение скорости прокрутки или числа клавиш; V-Slice не имеет прямого поля для переноса, проверьте вручную.');
        }
      } else for (const [lineIndex, line] of lines.entries()) {
        if (!line) continue;
        const role = text(line.type ?? line.position ?? line.role).toLowerCase();
        const player = ['player', 'boyfriend', 'bf', '1'].includes(role) || num(line.type, -1) === 1;
        const opponent = ['opponent', 'dad', '0'].includes(role) || num(line.type, -1) === 0;
        if (!player && !opponent) warnings.push(`Дополнительная линия ${lineIndex + 1} свернута на сторону противника; проверьте её ноты.`);
        if (num(line.keyCount, 4) > 4) warnings.push(`Линия ${lineIndex + 1} содержит больше четырёх клавиш; дорожки сверх стандартного формата V-Slice требуют ручной раскладки.`);
        for (const note of line.notes || []) {
          if (!note || typeof note !== 'object') continue;
          const lane = Math.trunc(num(note.id ?? note.data ?? note.direction));
          addNote(note.time ?? note.t, lane, player, note.sLen ?? note.length, note.type ?? note.kind);
        }
      }
    } else {
      for (const note of song.noteData || song.notes || []) {
        if (Array.isArray(note) && note.length >= 2) {
          const lane = Math.trunc(num(note[1]));
          const player = lane >= 4 ? true : (note.mustHit ?? note.isPlayer ?? true);
          addNote(note[0], lane, player, note[2], note[3]);
        } else if (note && typeof note === 'object') {
          const lane = Math.trunc(num(note.data ?? note.direction ?? note.id ?? note.d));
          const player = note.mustHit ?? note.isPlayer ?? true;
          addNote(note.time ?? note.t, lane, player, note.length ?? note.sLen ?? note.l, note.type ?? note.kind ?? note.k);
        }
      }
    }
    if (song.noteTypes?.length) warnings.push('Обнаружены пользовательские типы нот: название сохранено, обработчик типа нужно перенести вручную.');
    const remainingEvents = [];
    for (const event of events) {
      if (event.e === 'BPM Change' && num(event.v?.value1) > 0) {
        changes.push({ t: event.t, bpm: num(event.v.value1), n: 4, d: 4, bt: [4, 4, 4, 4] });
      } else remainingEvents.push(event);
    }
    changes.sort((a, b) => a.t - b.t);
    const changeMap = new Map();
    for (const change of changes) changeMap.set(change.t, { ...(changeMap.get(change.t) || {}), ...change });
    const uniqueChanges = [...changeMap.values()].sort((a, b) => a.t - b.t);
    return {
      notes: notes.sort((a, b) => a.t - b.t), events: remainingEvents.sort((a, b) => a.t - b.t), changes: uniqueChanges,
      speed: num(song.speed, 1) || 1, bpm: changes[0].bpm, warnings
    };
  }

  function difficultyOf(path, song) {
    const candidates = [baseName(path), path.split('/').slice(-2, -1)[0] || ''];
    for (const candidate of candidates) {
      const lower = candidate.toLowerCase().replace(/_/g, '-');
      const match = lower.match(/(?:^|[-. ])(easy|normal|hard|erect|nightmare)(?:$|[-. ])/);
      if (match) return clean(match[1]);
    }
    const custom = song.difficultyName || song.difficulty;
    if (custom && typeof custom === 'string') return clean(custom);
    const stem = baseName(path).replace(/-chart$/i, '');
    const tail = stem.split('-').pop();
    if (tail && !['json', 'chart', 'notes'].includes(tail.toLowerCase()) && stem.includes('-')) return clean(tail);
    if (Array.isArray(song.difficulties) && song.difficulties.length === 1) return clean(song.difficulties[0]);
    return 'normal';
  }

  function songIdOf(path, song) {
    const fromData = song.song || song.songName || song.name;
    if (fromData && typeof fromData === 'string') return clean(fromData);
    const parts = path.split('/');
    const dataAt = parts.findIndex((part) => part.toLowerCase() === 'songs');
    if (dataAt >= 0 && parts[dataAt + 1]) return clean(parts[dataAt + 1]);
    return clean(baseName(path).replace(/-(easy|normal|hard|erect|nightmare)$/i, ''));
  }

  function metadataFor(record, id) {
    const song = record.song;
    const lines = song.strumLines || song.strumlines || [];
    const lineCharacter = (predicate) => {
      const line = lines.find(predicate);
      return line?.characters?.[0] || line?.character || '';
    };
    const player = text(song.player1 || lineCharacter((line) => num(line.type, -1) === 1 || (line.type == null && line.isPlayer === true)), 'bf');
    const opponent = text(song.player2 || lineCharacter((line) => num(line.type, -1) === 0 || (line.type == null && line.isPlayer === false)), 'dad');
    const girlfriend = text(song.gfVersion || lineCharacter((line) => /gf|girlfriend/i.test(`${text(line.position)} ${text(line.id)}`)), 'gf');
    return {
      version: '2.2.4', songName: text(song.songName || song.song, id), artist: text(song.artist, 'Unknown'), charter: text(song.charter, 'Unknown'),
      playData: {
        songVariations: [], difficulties: Object.keys(record.charts),
        // Leave vocal ID lists out so V-Slice can resolve character-specific files or fall back to Voices.ogg.
        characters: { player, opponent, girlfriend, instrumental: '', altInstrumentals: [] },
        stage: text(song.stage, 'mainStage'), noteStyle: 'funkin', ratings: {}, album: null, previewStart: 0, previewEnd: 15000
      },
      offsets: { instrumental: 0, altInstrumentals: {}, vocals: {}, altVocals: {} }, looped: false,
      generatedBy: 'Psych-to-V-Slice mobile converter', timeFormat: 'ms', timeChanges: record.changes
    };
  }

  function setStatus(message, percent = null) {
    status.textContent = message;
    if (percent == null) progress.hidden = true;
    else { progress.hidden = false; progress.value = percent; }
  }

  input.addEventListener('change', () => {
    selected = input.files?.[0] || null;
    $('#filename').textContent = selected ? `${selected.name} (${(selected.size / 1048576).toFixed(1)} MiB)` : '';
    run.disabled = !selected;
    setStatus('');
  });

  run.addEventListener('click', async () => {
    run.disabled = true;
    try {
      if (!window.JSZip) throw new Error('Не загрузилась ZIP-библиотека. Проверьте соединение и перезагрузите страницу.');
      if (selected.size > 150 * 1024 * 1024) throw new Error('ZIP больше 150 МиБ. Используйте настольный конвертер, чтобы не переполнить память телефона.');
      setStatus('Проверяю архив…', 0);
      const zip = await JSZip.loadAsync(selected, { checkCRC32: false, createFolders: false });
      const files = Object.values(zip.files).filter((file) => !file.dir);
      const claimedSize = files.reduce((sum, file) => sum + (file._data?.uncompressedSize || 0), 0);
      if (files.length > 30000) throw new Error('В архиве больше 30 000 файлов; для телефона это слишком много записей.');
      if (claimedSize > 400 * 1024 * 1024) {
        throw new Error('Этот архив слишком велик для надёжной обработки в мобильном браузере. Используйте настольную инструкцию из README репозитория.');
      }
      const charts = [];
      const standaloneEvents = [];
      let checked = 0;
      for (const file of files) {
        if (!file.name.toLowerCase().endsWith('.json') || file._data?.uncompressedSize > 32 * 1024 * 1024) continue;
        try {
          const doc = JSON.parse(await file.async('string'));
          if (baseName(file.name).toLowerCase() === 'events') {
            const eventList = doc?.song?.events || doc?.events || [];
            if (Array.isArray(eventList)) standaloneEvents.push({ folder: file.name.split('/').slice(0, -1).join('/').toLowerCase(), events: eventsFrom(eventList), source: file.name });
            checked++;
            continue;
          }
          const parsed = parseChart(doc);
          if (parsed) charts.push({ file, ...parsed });
        } catch { /* Non-JSON files with a .json suffix are kept in legacy-assets. */ }
        checked++;
        if (checked % 30 === 0) setStatus(`Ищу чарты… (${checked} JSON)`, Math.min(20, Math.round(checked / Math.max(1, files.length) * 20)));
      }
      if (!charts.length) throw new Error('Psych-чарты не найдены. ZIP должен содержать JSON-чарты Psych Engine, не вложенный ZIP.');

      const songs = new Map();
      const report = {
        tool: 'Psych-to-V-Slice mobile converter', version: VERSION, source: selected.name,
        sources: [
          'https://github.com/ShadowMario/FNF-PsychEngine/blob/main/source/backend/Song.hx',
          'https://github.com/ShadowMario/FNF-PsychEngine/blob/main/source/states/editors/content/VSlice.hx',
          'https://github.com/MeguminBOT/FNF-PsychEngine/blob/master/source/backend/SongChart.hx',
          'https://github.com/FunkinCrew/Funkin/blob/main/docs/FNFC-SPEC.md',
          'https://funkincrew.github.io/funkin-modding-docs/02-custom-songs-and-custom-levels/02-03-adding-a-custom-level.html',
          'https://github.com/FunkinCrew/Funkin/blob/main/source/funkin/data/story/level/LevelData.hx'
        ],
        counts: { charts: 0, notes: 0, events: 0, audioFiles: 0, levels: 1 }, songs: [], warnings: [], unsupported: []
      };
      for (const item of charts) {
        const id = songIdOf(item.file.name, item.song);
        const diff = difficultyOf(item.file.name, item.song);
        const converted = convertChart(item.song, item.format, diff);
        const folder = item.file.name.split('/').slice(0, -1).join('/').toLowerCase();
        const separate = standaloneEvents.filter((entry) => entry.folder === folder).flatMap((entry) => entry.events);
        if (separate.length) {
          const merged = [...converted.events, ...separate];
          converted.events = merged.filter((event, index) => merged.findIndex((other) => other.t === event.t && other.e === event.e && JSON.stringify(other.v) === JSON.stringify(event.v)) === index).sort((a, b) => a.t - b.t);
        }
        let record = songs.get(id);
        if (!record) {
          record = { id, song: item.song, charts: {}, events: [], eventSignature: null, changes: converted.changes, sourceDirs: new Set(), sources: [] };
          songs.set(id, record);
        }
        const hasPriorCharts = Object.keys(record.charts).length > 0;
        if (Object.prototype.hasOwnProperty.call(record.charts, diff)) report.warnings.push(`${id}: сложность ${diff} найдена в нескольких файлах; последнее обнаружение заменит предыдущее.`);
        if (hasPriorCharts && JSON.stringify(record.changes) !== JSON.stringify(converted.changes)) report.warnings.push(`${id}: BPM/time signature отличаются между сложностями, но V-Slice хранит их в общих метаданных; сверяйте каждую сложность отдельно.`);
        if (record.eventSignature != null && record.eventSignature !== JSON.stringify(converted.events)) report.warnings.push(`${id}: события отличаются между сложностями; они объединены в общий список событий V-Slice, проверьте его вручную.`);
        if (record.eventSignature == null) record.eventSignature = JSON.stringify(converted.events);
        if (!hasPriorCharts) record.changes = converted.changes;
        record.charts[diff] = converted.notes;
        if (converted.events.length) {
          const mergedEvents = [...record.events, ...converted.events];
          record.events = mergedEvents.filter((event, index) => mergedEvents.findIndex((other) => other.t === event.t && other.e === event.e && JSON.stringify(other.v) === JSON.stringify(event.v)) === index).sort((a, b) => a.t - b.t);
        }
        record.sources.push(item.file.name);
        const parts = item.file.name.split('/');
        const songFolder = parts.findIndex((part) => part.toLowerCase() === 'songs');
        if (songFolder >= 0 && parts[songFolder + 1]) record.sourceDirs.add(parts[songFolder + 1].toLowerCase());
        report.counts.charts++;
        report.counts.notes += converted.notes.length;
        report.counts.events += converted.events.length;
        report.songs.push({ song: id, difficulty: diff, notes: converted.notes.length, events: converted.events.length, format: item.format, source: item.file.name });
        report.warnings.push(...converted.warnings.map((warning) => `${id}: ${warning}`));
      }

      const output = new JSZip();
      for (const record of songs.values()) {
        const stem = `data/songs/${record.id}/${record.id}`;
        output.file(`${stem}-chart.json`, json({ version: '2.0.0', scrollSpeed: { default: num(record.song.speed ?? record.song.scrollSpeed, 1) || 1 }, notes: record.charts, events: record.events, generatedBy: `Psych-to-V-Slice ${VERSION}` }));
        output.file(`${stem}-metadata.json`, json(metadataFor(record, record.id)));
        let hasInstrumental = false;
        for (const file of files) {
          const parts = file.name.split('/');
          const songsIndex = parts.findIndex((part) => part.toLowerCase() === 'songs');
          if (songsIndex < 0 || !record.sourceDirs.has((parts[songsIndex + 1] || '').toLowerCase())) continue;
          if (!/\.(ogg|mp3|wav|mp4|webm)$/i.test(file.name)) continue;
          const filename = parts.pop();
          const lower = filename.toLowerCase();
          const target = lower.startsWith('inst') ? filename.replace(/^Inst/i, 'Inst') : filename;
          output.file(`songs/${record.id}/${target}`, file.async('uint8array'), { compression: 'STORE' });
          report.counts.audioFiles++;
          if (/^inst(?:-[a-z0-9_-]+)?\.(ogg|mp3|wav)$/i.test(filename)) hasInstrumental = true;
        }
        if (!hasInstrumental) report.warnings.push(`${record.id}: не найден обязательный Inst-трек; V-Slice не сможет проиграть песню без инструментала.`);
      }
      // LevelData requires a non-empty title asset even for a hidden Freeplay-only level.
      const levelTitle = document.createElement('canvas');
      levelTitle.width = 1;
      levelTitle.height = 1;
      const levelContext = levelTitle.getContext('2d');
      levelContext.fillStyle = '#5145A5';
      levelContext.fillRect(0, 0, 1, 1);
      const levelTitleBlob = await new Promise((resolve) => levelTitle.toBlob(resolve, 'image/png'));
      if (levelTitleBlob) output.file('images/storymenu/titles/converted-songs.png', levelTitleBlob);
      output.file('data/levels/converted-songs.json', json({ version: '1.0.0', name: 'Converted Songs', titleAsset: 'storymenu/titles/converted-songs', background: '#5145A5', songs: [...songs.keys()], visible: false, props: [] }));

      let copied = 0;
      for (const file of files) {
        const lower = file.name.toLowerCase();
        if (/\.(lua|hx|hscript|frag|vert)$/i.test(lower)) report.unsupported.push({ file: file.name, reason: 'Скрипт сохранён без перевода; нужен ручной порт на V-Slice.' });
        if ($('#keep').checked) {
          const safePath = safeZipPath(file.name);
          if (safePath) output.file(`legacy-assets/${safePath}`, file.async('uint8array'), { compression: 'STORE' });
          else report.warnings.push(`Пропущен небезопасный путь в исходном ZIP: ${file.name}`);
        }
        copied++;
        if (copied % 30 === 0) setStatus(`Сохраняю ресурсы… (${copied}/${files.length})`, 20 + Math.round(copied / files.length * 50));
      }
      report.warnings.push('Проверьте в целевой версии FNF: BPM, нестандартные события и ноты, вокал, персонажей, сцены и включение песен в level.');
      if (report.unsupported.length) report.warnings.push(`${report.unsupported.length} скриптов оставлены в legacy-assets: Lua/HScript не конвертируется в игровую логику V-Slice автоматически.`);
      output.file('_polymod_meta.json', json({ title: 'Converted Psych mod', description: 'Converted chart scaffold; read conversion-report.json before play.', contributors: [{ name: 'Psych-to-V-Slice Converter', role: 'Conversion' }], api_version: '0.8.0', mod_version: '1.0.0', license: 'See original mod files' }));
      output.file('conversion-report.json', json(report));
      setStatus('Упаковываю V-Slice ZIP…', 75);
      const blob = await output.generateAsync({ type: 'blob', compression: 'DEFLATE', compressionOptions: { level: 3 } }, (meta) => setStatus(`Упаковка: ${Math.round(meta.percent)}%`, 75 + Math.round(meta.percent * 0.25)));
      const link = document.createElement('a');
      link.href = URL.createObjectURL(blob);
      link.download = `${selected.name.replace(/\.zip$/i, '')}-vslice.zip`;
      link.click();
      setTimeout(() => URL.revokeObjectURL(link.href), 60000);
      setStatus(`Готово: ${report.counts.charts} чартов, ${report.counts.notes} нот. Отчёт включён в ZIP.`, 100);
    } catch (error) {
      setStatus(`Ошибка: ${error?.message || error}`);
    } finally {
      run.disabled = !selected;
    }
  });
})();

