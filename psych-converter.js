/* Psych Engine chart and asset converter for V-Slice/Polymod. */
(() => {
  'use strict';

  const VERSION = '2.0.0';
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
    const song = doc.song && typeof doc.song === 'object' ? doc.song : doc;
    if (Array.isArray(song.notes) && song.notes.some((s) => s && Array.isArray(s.sectionNotes))) return { song, format: 'legacy' };
    if (Array.isArray(song.sections) && song.sections.some((s) => s && (Array.isArray(s.sectionNotes) || Array.isArray(s.notes)))) return { song, format: 'sections' };
    if (Array.isArray(song.strumLines) || Array.isArray(song.noteData) || Array.isArray(song.notes)) return { song, format: 'modern' };
    return null;
  }

  function eventsFrom(source) {
    const result = [];
    for (const event of source || []) {
      if (Array.isArray(event)) {
        const time = num(event[0]);
        for (const item of (Array.isArray(event[1]) ? event[1] : [])) {
          if (Array.isArray(item) && item.length) result.push({ t: time, e: text(item[0]), v: { value1: item[1] ?? '', value2: item[2] ?? '' } });
        }
      } else if (event && typeof event === 'object') {
        result.push({ t: num(event.t ?? event.time), e: text(event.e ?? event.name), v: event.v ?? event.values ?? {} });
      }
    }
    return result.sort((a, b) => a.t - b.t);
  }

  function convertChart(song, format, difficulty) {
    const notes = [];
    const changes = [{ t: 0, bpm: num(song.bpm, 100) || 100, n: 4, d: 4, bt: [4, 4, 4, 4] }];
    const warnings = [];
    if (format === 'legacy' || format === 'sections') {
      let sectionTime = 0;
      let currentBpm = num(song.bpm, 100) || 100;
      for (const section of (song.notes || song.sections || [])) {
        if (!section || typeof section !== 'object') continue;
        if (section.changeBPM && num(section.bpm) > 0) {
          currentBpm = num(section.bpm);
          changes.push({ t: sectionTime, bpm: currentBpm, n: 4, d: 4, bt: [4, 4, 4, 4] });
        }
        for (const note of (section.sectionNotes || section.notes || [])) {
          if (Array.isArray(note) && note.length >= 2) {
            const lane = Math.trunc(num(note[1]));
            const player = lane >= 4 ? !section.mustHitSection : !!section.mustHitSection;
            notes.push({ t: num(note[0]), d: ((lane % 4) + 4) % 4 + (player ? 0 : 4), l: Math.max(0, num(note[2])), k: text(note[3]), p: [] });
          } else if (note && typeof note === 'object') {
            const lane = Math.trunc(num(note.data ?? note.id ?? note.direction));
            const player = note.mustHit ?? note.isPlayer ?? section.mustHitSection ?? true;
            notes.push({ t: num(note.time ?? note.t), d: ((lane % 4) + 4) % 4 + (player ? 0 : 4), l: Math.max(0, num(note.length ?? note.sLen)), k: text(note.type ?? note.kind), p: [] });
          }
        }
        const stepCount = num(section.lengthInSteps, 16) || 16;
        sectionTime += 60000 / currentBpm * stepCount / 4;
      }
    } else if (Array.isArray(song.strumLines)) {
      for (const [lineIndex, line] of song.strumLines.entries()) {
        if (!line) continue;
        const role = text(line.type ?? line.position ?? line.role).toLowerCase();
        const player = ['player', 'boyfriend', 'bf', '1'].includes(role) || num(line.type, -1) === 1;
        const opponent = ['opponent', 'dad', '0'].includes(role) || num(line.type, -1) === 0;
        if (!player && !opponent) warnings.push(`Дополнительная линия ${lineIndex + 1} свернута на сторону противника; проверьте её ноты.`);
        for (const note of line.notes || []) {
          if (!note || typeof note !== 'object') continue;
          const lane = Math.trunc(num(note.id ?? note.data ?? note.direction));
          notes.push({ t: num(note.time ?? note.t), d: ((lane % 4) + 4) % 4 + (player ? 0 : 4), l: Math.max(0, num(note.sLen ?? note.length)), k: text(note.type ?? note.kind), p: [] });
        }
      }
    } else {
      for (const note of song.noteData || song.notes || []) {
        if (Array.isArray(note) && note.length >= 2) {
          const lane = Math.trunc(num(note[1]));
          const player = lane >= 4 ? true : (note.mustHit ?? note.isPlayer ?? true);
          notes.push({ t: num(note[0]), d: ((lane % 4) + 4) % 4 + (player ? 0 : 4), l: Math.max(0, num(note[2])), k: text(note[3]), p: [] });
        } else if (note && typeof note === 'object') {
          const lane = Math.trunc(num(note.data ?? note.direction ?? note.id));
          const player = note.mustHit ?? note.isPlayer ?? true;
          notes.push({ t: num(note.time ?? note.t), d: ((lane % 4) + 4) % 4 + (player ? 0 : 4), l: Math.max(0, num(note.length ?? note.sLen)), k: text(note.type ?? note.kind), p: [] });
        }
      }
    }
    if (song.noteTypes?.length) warnings.push('Обнаружены пользовательские типы нот: названия сохранены, их поведение требует ручного переноса.');
    return {
      notes: notes.sort((a, b) => a.t - b.t), events: eventsFrom(song.events), changes,
      speed: num(song.speed, 1) || 1, bpm: changes[0].bpm, warnings
    };
  }

  function difficultyOf(path, song) {
    const standard = ['easy', 'normal', 'hard', 'erect', 'nightmare'];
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
    return standard.includes('normal') ? 'normal' : 'normal';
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
    return {
      version: '2.2.4', songName: text(song.songName || song.song, id), artist: text(song.artist, 'Unknown'), charter: text(song.charter, 'Unknown'),
      playData: {
        songVariations: [], difficulties: Object.keys(record.charts),
        characters: { player: text(song.player1, 'bf'), opponent: text(song.player2, 'dad'), girlfriend: text(song.gfVersion, 'gf'), instrumental: '', altInstrumentals: [], opponentVocals: [], playerVocals: [] },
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
      setStatus('Проверяю архив…', 0);
      const zip = await JSZip.loadAsync(selected, { checkCRC32: false, createFolders: false });
      const files = Object.values(zip.files).filter((file) => !file.dir);
      const claimedSize = files.reduce((sum, file) => sum + (file._data?.uncompressedSize || 0), 0);
      if (selected.size > 350 * 1024 * 1024 || claimedSize > 900 * 1024 * 1024) {
        throw new Error('Этот архив слишком велик для надёжной обработки в мобильном браузере. Используйте настольную инструкцию из README репозитория.');
      }
      const charts = [];
      let checked = 0;
      for (const file of files) {
        if (!file.name.toLowerCase().endsWith('.json') || file._data?.uncompressedSize > 32 * 1024 * 1024) continue;
        try {
          const doc = JSON.parse(await file.async('string'));
          const parsed = parseChart(doc);
          if (parsed && !/(^|\/)events\.json$/i.test(file.name)) charts.push({ file, ...parsed });
        } catch { /* Non-JSON files with a .json suffix are kept in legacy-assets. */ }
        checked++;
        if (checked % 30 === 0) setStatus(`Ищу чарты… (${checked} JSON)`, Math.min(20, Math.round(checked / Math.max(1, files.length) * 20)));
      }
      if (!charts.length) throw new Error('Psych-чарты не найдены. ZIP должен содержать JSON-чарты Psych Engine, не вложенный ZIP.');

      const songs = new Map();
      const report = { tool: 'Psych-to-V-Slice mobile converter', version: VERSION, source: selected.name, counts: { charts: 0, notes: 0, events: 0 }, songs: [], warnings: [], unsupported: [] };
      for (const item of charts) {
        const id = songIdOf(item.file.name, item.song);
        const diff = difficultyOf(item.file.name, item.song);
        const converted = convertChart(item.song, item.format, diff);
        let record = songs.get(id);
        if (!record) {
          record = { id, song: item.song, charts: {}, events: [], changes: converted.changes, sourceDirs: new Set(), sources: [] };
          songs.set(id, record);
        }
        if (record.charts[diff]) report.warnings.push(`${id}: сложность ${diff} найдена в нескольких файлах; данные объединены.`);
        record.charts[diff] = converted.notes;
        if (converted.events.length) record.events = converted.events;
        record.changes = converted.changes;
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
        output.file(`${stem}-chart.json`, json({ version: '2.0.0', scrollSpeed: { default: num(record.song.speed, 1) || 1 }, notes: record.charts, events: record.events, generatedBy: `Psych-to-V-Slice ${VERSION}` }));
        output.file(`${stem}-metadata.json`, json(metadataFor(record, record.id)));
        for (const file of files) {
          const parts = file.name.split('/');
          const songsIndex = parts.findIndex((part) => part.toLowerCase() === 'songs');
          if (songsIndex < 0 || !record.sourceDirs.has((parts[songsIndex + 1] || '').toLowerCase())) continue;
          if (!/\.(ogg|mp3|wav|mp4|webm)$/i.test(file.name)) continue;
          const filename = parts.pop();
          const lower = filename.toLowerCase();
          const target = lower.startsWith('inst') ? filename.replace(/^Inst/i, 'Inst') : filename;
          output.file(`songs/${record.id}/${target}`, file.async('uint8array'));
        }
      }

      let copied = 0;
      for (const file of files) {
        const lower = file.name.toLowerCase();
        if (/\.(lua|hx|hscript|frag|vert)$/i.test(lower)) report.unsupported.push({ file: file.name, reason: 'Скрипт сохранён без перевода; нужен ручной порт на V-Slice.' });
        if ($('#keep').checked) {
          const safePath = safeZipPath(file.name);
          if (safePath) output.file(`legacy-assets/${safePath}`, file.async('uint8array'));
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

