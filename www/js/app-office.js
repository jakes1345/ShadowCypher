    // ─── Office tab switcher ──────────────────────────────────────────────────

    const _OFFICE_TABS = ['docs', 'sheets', 'slides'];

    function officeShowTab(name) {
        for (const t of _OFFICE_TABS) {
            document.getElementById(`office-${t}`).style.display = 'none';
            const btn = document.getElementById(`office-tab-${t}`);
            btn.style.background = 'transparent';
            btn.style.color = '#888';
        }
        document.getElementById(`office-${name}`).style.display = 'flex';
        const active = document.getElementById(`office-tab-${name}`);
        active.style.background = 'var(--accent-primary)';
        active.style.color = '#000';
        if (name === 'sheets' && !_sheetInited) sheetInit();
        if (name === 'slides' && !_slideInited) slideInit();
    }

    // ─── DOCUMENT EDITOR ─────────────────────────────────────────────────────

    let _docDirty = false;
    let _docAutoSaveTimer = null;

    function docCmd(cmd, val) {
        document.getElementById('doc-editor').focus();
        document.execCommand(cmd, false, val ?? null);
        docUpdateToolbar();
    }

    function docFormatBlock(tag) {
        if (!tag) return;
        document.getElementById('doc-editor').focus();
        document.execCommand('formatBlock', false, tag);
    }

    function docUpdateToolbar() {
        const cmds = ['bold','italic','underline'];
        const ids  = ['doc-btn-bold','doc-btn-italic','doc-btn-underline'];
        for (let i = 0; i < cmds.length; i++) {
            const active = document.queryCommandState(cmds[i]);
            document.getElementById(ids[i]).style.background = active
                ? 'rgba(180,74,255,0.4)' : 'rgba(180,74,255,0.06)';
            document.getElementById(ids[i]).style.color = active ? '#fff' : '#ccc';
        }
    }

    function docOnInput() {
        _docDirty = true;
        const editor = document.getElementById('doc-editor');
        const text = editor.innerText || '';
        const words = text.trim() ? text.trim().split(/\s+/).length : 0;
        document.getElementById('doc-status').textContent =
            `${words} word${words !== 1 ? 's' : ''} · ${text.length} chars · Unsaved`;
        clearTimeout(_docAutoSaveTimer);
        _docAutoSaveTimer = setTimeout(docAutoSave, 30_000);
    }

    function docAutoSave() {
        const name = document.getElementById('doc-name').value.trim() || 'Untitled Document';
        const html = document.getElementById('doc-editor').innerHTML;
        try {
            const docs = JSON.parse(localStorage.getItem('sc_office_docs') || '{}');
            docs[name] = { html, saved: new Date().toISOString() };
            localStorage.setItem('sc_office_docs', JSON.stringify(docs));
            _docDirty = false;
            const text = document.getElementById('doc-editor').innerText || '';
            const words = text.trim() ? text.trim().split(/\s+/).length : 0;
            document.getElementById('doc-status').textContent =
                `${words} word${words !== 1 ? 's' : ''} · ${text.length} chars · Saved locally`;
            document.getElementById('office-save-status').textContent = 'SAVED ' + new Date().toLocaleTimeString();
        } catch {}
    }

    function docNew() {
        if (_docDirty && !confirm('Discard unsaved changes?')) return;
        document.getElementById('doc-editor').innerHTML = '<p>Start writing…</p>';
        document.getElementById('doc-name').value = 'Untitled Document';
        document.getElementById('doc-status').textContent = '0 words · 0 chars';
        _docDirty = false;
    }

    function docSave() {
        docAutoSave();
        showToast('Document saved locally', 'success');
    }

    function docLoad() {
        try {
            const docs = JSON.parse(localStorage.getItem('sc_office_docs') || '{}');
            const names = Object.keys(docs);
            if (!names.length) { showToast('No saved documents', 'info'); return; }
            const choice = prompt(`Open which document?\n${names.map((n,i) => `${i+1}. ${n}`).join('\n')}\n\nEnter number or name:`);
            if (!choice) return;
            const idx = parseInt(choice) - 1;
            const name = !isNaN(idx) && idx >= 0 ? names[idx] : choice.trim();
            if (!docs[name]) { showToast('Document not found', 'error'); return; }
            document.getElementById('doc-editor').innerHTML = docs[name].html;
            document.getElementById('doc-name').value = name;
            _docDirty = false;
            docOnInput();
        } catch (e) { showToast('Failed to load: ' + e.message, 'error'); }
    }

    function docExport(fmt) {
        const name = document.getElementById('doc-name').value.trim() || 'document';
        const html = document.getElementById('doc-editor').innerHTML;
        const text = document.getElementById('doc-editor').innerText;
        let content, mime, ext;
        if (fmt === 'html') {
            content = `<!DOCTYPE html><html><head><meta charset="UTF-8"><title>${escapeHtml(name)}</title><style>body{max-width:760px;margin:60px auto;font-family:Georgia,serif;font-size:1rem;line-height:1.8;color:#222;}h1,h2,h3{color:#000;}pre{background:#f4f4f4;padding:16px;overflow-x:auto;}</style></head><body>${html}</body></html>`;
            mime = 'text/html'; ext = 'html';
        } else {
            content = text; mime = 'text/plain'; ext = 'txt';
        }
        const a = document.createElement('a');
        a.href = URL.createObjectURL(new Blob([content], { type: mime }));
        a.download = `${name}.${ext}`;
        a.click();
        setTimeout(() => URL.revokeObjectURL(a.href), 5000);
    }

    document.addEventListener('selectionchange', () => {
        if (document.getElementById('office-docs')?.style.display !== 'none') {
            docUpdateToolbar();
        }
    });

    // ─── SPREADSHEET ─────────────────────────────────────────────────────────

    const SHEET_COLS = 26;
    const SHEET_ROWS = 100;
    let _sheetData = {};       // { 'A1': '=SUM(A2:A5)', ... }
    let _sheetSelected = 'A1';
    let _sheetInited = false;

    function sheetColLetter(i) { return String.fromCharCode(65 + i); }

    function sheetCellId(col, row) { return `${sheetColLetter(col)}${row + 1}`; }

    function sheetInit() {
        _sheetInited = true;
        _sheetData = {};
        sheetRender();
    }

    function sheetNew() {
        if (Object.keys(_sheetData).length && !confirm('Clear the sheet?')) return;
        _sheetData = {};
        sheetRender();
    }

    function sheetRender() {
        const grid = document.getElementById('sheet-grid');
        let html = '<thead><tr><th style="width:40px;background:#111;border:1px solid #1a1a1a;"></th>';
        for (let c = 0; c < SHEET_COLS; c++) {
            html += `<th style="min-width:80px;max-width:160px;padding:3px 6px;background:#111;border:1px solid #1a1a1a;color:var(--accent-primary);font-size:0.68rem;letter-spacing:1px;font-weight:500;text-align:center;">${sheetColLetter(c)}</th>`;
        }
        html += '</tr></thead><tbody>';
        for (let r = 0; r < SHEET_ROWS; r++) {
            html += `<tr><td style="padding:3px 8px;background:#0a0a12;border:1px solid #141420;color:#444;font-size:0.65rem;text-align:right;user-select:none;">${r + 1}</td>`;
            for (let c = 0; c < SHEET_COLS; c++) {
                const id = sheetCellId(c, r);
                const val = sheetDisplayValue(id);
                const isSel = id === _sheetSelected;
                html += `<td id="sc-${id}"
                    data-on-click="sheetSelectCell(this.dataset.arg)" data-arg="${escapeHtml(String(id))}"
                    data-on-dblclick="sheetStartEdit(this.dataset.arg)" data-arg="${escapeHtml(String(id))}"
                    style="padding:2px 6px;border:1px solid ${isSel ? 'rgba(180,74,255,0.5)' : '#141420'};background:${isSel ? 'rgba(180,74,255,0.08)' : 'transparent'};color:#ddd;font-size:0.78rem;white-space:nowrap;overflow:hidden;max-width:160px;cursor:default;"
                    title="${escapeHtml(String(val))}">${escapeHtml(String(val))}</td>`;
            }
            html += '</tr>';
        }
        html += '</tbody>';
        grid.innerHTML = html;
    }

    function sheetRefreshCell(id) {
        const el = document.getElementById(`sc-${id}`);
        if (!el) return;
        const val = sheetDisplayValue(id);
        el.textContent = String(val);
        el.title = String(val);
    }

    function sheetSelectCell(id) {
        const prev = _sheetSelected;
        _sheetSelected = id;
        const prevEl = document.getElementById(`sc-${prev}`);
        if (prevEl) { prevEl.style.border = '1px solid #141420'; prevEl.style.background = 'transparent'; }
        const el = document.getElementById(`sc-${id}`);
        if (el) { el.style.border = '1px solid rgba(180,74,255,0.5)'; el.style.background = 'rgba(180,74,255,0.08)'; }
        document.getElementById('sheet-cell-ref').value = id;
        document.getElementById('sheet-formula-bar').value = _sheetData[id] ?? '';
        document.getElementById('sheet-formula-bar').focus();
    }

    function sheetStartEdit(id) {
        sheetSelectCell(id);
        const bar = document.getElementById('sheet-formula-bar');
        bar.focus();
        bar.select();
    }

    function sheetFormulaBarInput() {
        const val = document.getElementById('sheet-formula-bar').value;
        _sheetData[_sheetSelected] = val;
        sheetRefreshCell(_sheetSelected);
    }

    function sheetFormulaKeydown(e) {
        if (e.key === 'Enter') {
            e.preventDefault();
            // Move down one row
            const [col, ...rowParts] = _sheetSelected.split('');
            const row = parseInt(rowParts.join(''));
            const nextId = `${col}${Math.min(row + 1, SHEET_ROWS)}`;
            sheetSelectCell(nextId);
        } else if (e.key === 'Tab') {
            e.preventDefault();
            const col = _sheetSelected.charCodeAt(0) - 65;
            const row = parseInt(_sheetSelected.slice(1)) - 1;
            const nextCol = (col + 1) % SHEET_COLS;
            sheetSelectCell(`${sheetColLetter(nextCol)}${row + 1}`);
        }
    }

    function sheetDisplayValue(id) {
        const raw = _sheetData[id] ?? '';
        if (!raw || !String(raw).startsWith('=')) return raw;
        try { return sheetEval(String(raw).slice(1)); }
        catch { return '#ERR'; }
    }

    function sheetGetNum(id) {
        const v = sheetDisplayValue(id);
        return isNaN(parseFloat(v)) ? 0 : parseFloat(v);
    }

    function sheetRange(startId, endId) {
        const startCol = startId.charCodeAt(0) - 65;
        const startRow = parseInt(startId.slice(1)) - 1;
        const endCol   = endId.charCodeAt(0) - 65;
        const endRow   = parseInt(endId.slice(1)) - 1;
        const cells = [];
        for (let r = Math.min(startRow, endRow); r <= Math.max(startRow, endRow); r++) {
            for (let c = Math.min(startCol, endCol); c <= Math.max(startCol, endCol); c++) {
                cells.push(sheetCellId(c, r));
            }
        }
        return cells;
    }

    function sheetEval(expr) {
        const upper = expr.toUpperCase();
        // Range function: SUM(A1:A5)
        const fnMatch = upper.match(/^(SUM|AVG|COUNT|MIN|MAX|COUNTA)\(([A-Z]+\d+):([A-Z]+\d+)\)$/);
        if (fnMatch) {
            const [, fn, a, b] = fnMatch;
            const nums = sheetRange(a, b).map(id => sheetGetNum(id));
            if (fn === 'SUM')   return nums.reduce((a, b) => a + b, 0);
            if (fn === 'MIN')   return Math.min(...nums);
            if (fn === 'MAX')   return Math.max(...nums);
            if (fn === 'COUNT') return nums.filter(n => n !== 0).length;
            if (fn === 'COUNTA') return sheetRange(a, b).filter(id => (_sheetData[id] ?? '') !== '').length;
            if (fn === 'AVG')   return nums.length ? nums.reduce((a, b) => a + b, 0) / nums.length : 0;
        }
        // Substitute cell refs then eval arithmetic
        const subst = upper.replace(/([A-Z]+)(\d+)/g, (_, col, row) => {
            const num = sheetGetNum(`${col}${row}`);
            return String(num);
        });
        // Safe eval: only digits, operators, parens, spaces, dots
        if (!/^[\d\s+\-*/().%,^]+$/.test(subst)) return '#INVALID';
        // eslint-disable-next-line no-new-func
        return Function('"use strict";return(' + subst + ')')();
    }

    function sheetExportCsv() {
        let csv = '';
        for (let r = 0; r < SHEET_ROWS; r++) {
            const row = [];
            for (let c = 0; c < SHEET_COLS; c++) {
                const v = sheetDisplayValue(sheetCellId(c, r));
                row.push(String(v).includes(',') ? `"${String(v).replace(/"/g,'""')}"` : String(v));
            }
            // Trim trailing empty cells
            while (row.length && !row[row.length - 1]) row.pop();
            csv += row.join(',') + '\n';
        }
        // Trim trailing empty rows
        const lines = csv.trimEnd().split('\n');
        while (lines.length && !lines[lines.length-1].trim()) lines.pop();
        const a = document.createElement('a');
        a.href = URL.createObjectURL(new Blob([lines.join('\n')], { type: 'text/csv' }));
        a.download = 'sheet.csv';
        a.click();
        setTimeout(() => URL.revokeObjectURL(a.href), 5000);
    }

    function sheetImportCsv() { document.getElementById('sheet-csv-input').click(); }

    function sheetLoadCsv(input) {
        const file = input.files[0];
        if (!file) return;
        const reader = new FileReader();
        reader.onload = e => {
            _sheetData = {};
            const lines = e.target.result.split(/\r?\n/);
            for (let r = 0; r < Math.min(lines.length, SHEET_ROWS); r++) {
                const cells = lines[r].split(',');
                for (let c = 0; c < Math.min(cells.length, SHEET_COLS); c++) {
                    const v = cells[c].replace(/^"(.*)"$/, '$1').replace(/""/g, '"');
                    if (v) _sheetData[sheetCellId(c, r)] = v;
                }
            }
            sheetRender();
        };
        reader.readAsText(file);
        input.value = '';
    }

    // ─── PRESENTATIONS ───────────────────────────────────────────────────────

    const SLIDE_THEMES = {
        dark:   { bg: '#0d0d1a', titleColor: '#ffffff', bodyColor: '#a0a0c0', accent: '#b44aff' },
        purple: { bg: '#1a0a2e', titleColor: '#e0c0ff', bodyColor: '#c0a0e0', accent: '#c060ff' },
        matrix: { bg: '#001100', titleColor: '#00ff41', bodyColor: '#00cc33', accent: '#00ff00' },
        light:  { bg: '#ffffff', titleColor: '#1a1a1a', bodyColor: '#444444', accent: '#6600cc' },
        ocean:  { bg: '#020b18', titleColor: '#90d0ff', bodyColor: '#6090b0', accent: '#00aaff' },
    };

    let _slides = [];
    let _currentSlide = 0;
    let _slideTheme = 'dark';
    let _slideInited = false;
    let _presentIdx = 0;

    function slideInit() {
        _slideInited = true;
        _slides = [
            { title: 'Shadow Office', body: 'Click to edit this slide\nUse the toolbar to add slides and change themes' },
        ];
        _currentSlide = 0;
        slidePanelRender();
        slideShowCurrent();
    }

    function slidePanelRender() {
        const panel = document.getElementById('slide-panel');
        panel.innerHTML = '';
        const theme = SLIDE_THEMES[_slideTheme];
        _slides.forEach((s, i) => {
            const div = document.createElement('div');
            div.style.cssText = `background:${theme.bg};border:2px solid ${i === _currentSlide ? 'var(--accent-primary)' : 'rgba(180,74,255,0.1)'};border-radius:4px;padding:6px;cursor:pointer;position:relative;aspect-ratio:16/9;overflow:hidden;flex-shrink:0;`;
            div.innerHTML = `
                <div style="font-size:0.55rem;font-weight:700;color:${theme.titleColor};overflow:hidden;white-space:nowrap;text-overflow:ellipsis;">${escapeHtml(s.title||'')}</div>
                <div style="font-size:0.4rem;color:${theme.bodyColor};margin-top:2px;overflow:hidden;display:-webkit-box;-webkit-line-clamp:3;-webkit-box-orient:vertical;">${escapeHtml(s.body||'')}</div>
                <div style="position:absolute;bottom:3px;right:4px;font-size:0.45rem;color:rgba(255,255,255,0.25);">${i+1}</div>`;
            div.onclick = () => { _currentSlide = i; slidePanelRender(); slideShowCurrent(); };
            panel.appendChild(div);
        });
    }

    function slideShowCurrent() {
        const s = _slides[_currentSlide];
        if (!s) return;
        const theme = SLIDE_THEMES[_slideTheme];
        document.getElementById('slide-bg').style.background = theme.bg;
        const titleEl = document.getElementById('slide-title-el');
        const bodyEl  = document.getElementById('slide-body-el');
        titleEl.style.color = theme.titleColor;
        bodyEl.style.color  = theme.bodyColor;
        titleEl.innerText = s.title || '';
        bodyEl.innerText  = s.body  || '';
    }

    function slideSyncCurrent() {
        if (!_slides[_currentSlide]) return;
        _slides[_currentSlide].title = document.getElementById('slide-title-el').innerText;
        _slides[_currentSlide].body  = document.getElementById('slide-body-el').innerText;
        // Refresh thumbnail
        slidePanelRender();
    }

    function slideAddSlide() {
        _slides.splice(_currentSlide + 1, 0, { title: 'New Slide', body: '' });
        _currentSlide++;
        slidePanelRender();
        slideShowCurrent();
    }

    function slideDuplicateCurrent() {
        const s = _slides[_currentSlide];
        _slides.splice(_currentSlide + 1, 0, { ...s });
        _currentSlide++;
        slidePanelRender();
        slideShowCurrent();
    }

    function slideDeleteCurrent() {
        if (_slides.length <= 1) { showToast('Cannot delete the only slide', 'warning'); return; }
        _slides.splice(_currentSlide, 1);
        _currentSlide = Math.max(0, _currentSlide - 1);
        slidePanelRender();
        slideShowCurrent();
    }

    function slideSetTheme(name) {
        _slideTheme = name;
        slidePanelRender();
        slideShowCurrent();
    }

    function slidePresent() {
        _presentIdx = _currentSlide;
        presentShowSlide(_presentIdx);
        document.getElementById('slide-present-overlay').style.display = 'flex';
    }

    function slideEndPresent() {
        document.getElementById('slide-present-overlay').style.display = 'none';
    }

    function presentShowSlide(idx) {
        const s = _slides[idx];
        if (!s) return;
        const theme = SLIDE_THEMES[_slideTheme];
        document.getElementById('present-bg').style.background = theme.bg;
        document.getElementById('present-title').style.color = theme.titleColor;
        document.getElementById('present-body').style.color  = theme.bodyColor;
        document.getElementById('present-title').innerText = s.title || '';
        document.getElementById('present-body').innerText  = s.body  || '';
        document.getElementById('present-counter').textContent = `${idx + 1} / ${_slides.length}`;
    }

    function presentNav(dir) {
        _presentIdx = Math.max(0, Math.min(_slides.length - 1, _presentIdx + dir));
        presentShowSlide(_presentIdx);
    }

    document.addEventListener('keydown', e => {
        const overlay = document.getElementById('slide-present-overlay');
        if (overlay?.style.display === 'flex') {
            if (e.key === 'ArrowRight' || e.key === 'ArrowDown' || e.key === ' ') { e.preventDefault(); presentNav(1); }
            if (e.key === 'ArrowLeft'  || e.key === 'ArrowUp')  { e.preventDefault(); presentNav(-1); }
            if (e.key === 'Escape') slideEndPresent();
        }
    });

    function slideExportJson() {
        const a = document.createElement('a');
        a.href = URL.createObjectURL(new Blob([JSON.stringify({ theme: _slideTheme, slides: _slides }, null, 2)], { type: 'application/json' }));
        a.download = 'presentation.json';
        a.click();
        setTimeout(() => URL.revokeObjectURL(a.href), 5000);
    }

    // Initialize office when nav tab is first clicked
    
