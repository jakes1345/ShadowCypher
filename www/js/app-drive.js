    let _driveFiles = [];
    let _driveFiltered = [];
    let _driveView = 'grid';
    let _drivePreviewFile = null;
    let _driveLoading = false;

    const DRIVE_ICONS = {
        'image/': '🖼', 'text/': '📄', 'application/pdf': '📕',
        'audio/': '🎵', 'video/': '🎬', 'application/zip': '📦', 'default': '📎',
    };
    function driveIcon(type) {
        for (const [prefix, icon] of Object.entries(DRIVE_ICONS)) {
            if (type.startsWith(prefix) || type === prefix) return icon;
        }
        return DRIVE_ICONS.default;
    }
    function driveFmt(bytes) {
        if (bytes < 1024) return bytes + ' B';
        if (bytes < 1024*1024) return (bytes/1024).toFixed(1) + ' KB';
        return (bytes/(1024*1024)).toFixed(1) + ' MB';
    }

    async function driveLoad() {
        if (!_sessionApiKey) return;
        if (_driveLoading) return;
        _driveLoading = true;
        const grid = document.getElementById('drive-files-grid');
        grid.innerHTML = '<div style="text-align:center;color:var(--text-secondary);font-size:0.8rem;padding:60px 0;grid-column:1/-1;">Loading…</div>';
        try {
            const data = await callApi('/v1/files');
            _driveFiles = data.files || [];
            _driveFiltered = [..._driveFiles];
            const bar = document.getElementById('drive-storage-bar');
            if (bar) bar.innerText = `${_driveFiles.length} files · ${driveFmt(data.total_bytes || 0)} used`;
            driveFilter(document.getElementById('drive-search')?.value || '');
        } catch (e) {
            grid.innerHTML = `<div style="text-align:center;color:#f87171;font-size:0.8rem;padding:60px 0;grid-column:1/-1;">Error: ${escapeHtml(e.message)}</div>`;
        } finally { _driveLoading = false; }
    }

    function driveRender() {
        const grid = document.getElementById('drive-files-grid');
        if (!_driveFiltered.length) {
            grid.innerHTML = '<div style="text-align:center;color:var(--text-secondary);font-size:0.8rem;padding:60px 0;grid-column:1/-1;">No files yet — upload something!</div>';
            return;
        }
        grid.style.gridTemplateColumns = _driveView === 'grid' ? 'repeat(auto-fill,minmax(150px,1fr))' : '1fr';
        grid.innerHTML = '';
        for (const file of _driveFiltered) {
            const card = document.createElement('div');
            const date = file.uploaded_at ? new Date(file.uploaded_at).toLocaleDateString() : '';
            if (_driveView === 'grid') {
                card.style.cssText = 'background:rgba(180,74,255,0.05);border:1px solid rgba(180,74,255,0.18);border-radius:6px;padding:14px 12px;cursor:pointer;display:flex;flex-direction:column;gap:6px;transition:border-color .15s;';
                card.innerHTML = `<div style="font-size:2rem;line-height:1;">${driveIcon(file.type)}</div>
                    <div style="font-size:0.75rem;color:#fff;font-weight:600;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;" title="${escapeHtml(file.name)}">${escapeHtml(file.name)}</div>
                    <div style="font-size:0.62rem;color:var(--text-secondary);">${driveFmt(file.size)}</div>
                    <div style="font-size:0.6rem;color:#555;">${date}</div>`;
            } else {
                card.style.cssText = 'background:rgba(180,74,255,0.04);border:1px solid rgba(180,74,255,0.12);border-radius:4px;padding:10px 14px;cursor:pointer;display:flex;align-items:center;gap:12px;transition:border-color .15s;';
                card.innerHTML = `<span style="font-size:1.2rem;flex-shrink:0;">${driveIcon(file.type)}</span>
                    <span style="flex:1;font-size:0.8rem;color:#fff;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;">${escapeHtml(file.name)}</span>
                    <span style="font-size:0.72rem;color:var(--text-secondary);flex-shrink:0;">${driveFmt(file.size)}</span>
                    <span style="font-size:0.7rem;color:#555;flex-shrink:0;">${date}</span>`;
            }
            card.onmouseenter = () => card.style.borderColor = 'var(--accent-primary)';
            card.onmouseleave = () => card.style.borderColor = _driveView === 'grid' ? 'rgba(180,74,255,0.18)' : 'rgba(180,74,255,0.12)';
            card.onclick = () => driveOpenPreview(file);
            grid.appendChild(card);
        }
    }

    function driveFilter(q) {
        const lq = (q || '').toLowerCase();
        _driveFiltered = lq ? _driveFiles.filter(f => f.name.toLowerCase().includes(lq)) : [..._driveFiles];
        driveRender();
    }

    function driveSetView(v) {
        _driveView = v;
        document.getElementById('drive-btn-grid').style.background = v === 'grid' ? 'var(--accent-primary)' : 'transparent';
        document.getElementById('drive-btn-grid').style.color = v === 'grid' ? '#000' : 'var(--accent-primary)';
        document.getElementById('drive-btn-list').style.background = v === 'list' ? 'var(--accent-primary)' : 'transparent';
        document.getElementById('drive-btn-list').style.color = v === 'list' ? '#000' : 'var(--accent-primary)';
        driveRender();
    }

    // Drive files are sealed to this account's identity key before they leave the
    // browser, so R2 holds only ciphertext (files.ts). Without an unlocked key
    // (an account that has not set one up) files go up as they are.
    async function driveUploadOne(file) {
        const form = new FormData();
        if (_identityKey) {
            const plain = new Uint8Array(await file.arrayBuffer());
            const message = await openpgp.createMessage({ binary: plain });
            const sealed = await openpgp.encrypt({ message, encryptionKeys: _identityKey.toPublic(), format: 'binary' });
            form.append('file', new Blob([sealed], { type: 'application/pgp-encrypted' }), file.name);
            form.append('plain_type', file.type || 'application/octet-stream');
        } else {
            form.append('file', file);
        }
        const res = await fetch(API_BASE + '/v1/files/upload', {
            method: 'POST',
            headers: { Authorization: `Bearer ${_sessionApiKey}` },
            body: form,
        });
        const data = await res.json().catch(() => ({}));
        if (!res.ok || !data.ok) throw new Error(data.error || `HTTP ${res.status}`);
        return data;
    }

    // The file's bytes as a Blob of its real type, opened here when it is sealed.
    async function driveFetchPlain(file) {
        const res = await fetch(`${API_BASE}/v1/files/${encodeURIComponent(file.key)}`, {
            headers: { Authorization: `Bearer ${_sessionApiKey}` },
        });
        if (!res.ok) throw new Error(`HTTP ${res.status}`);
        const bytes = new Uint8Array(await res.arrayBuffer());
        if (!file.sealed) return new Blob([bytes], { type: file.type });
        if (!_identityKey) throw new Error('This file is end-to-end encrypted. Sign in again with your password to unlock your key.');
        const message = await openpgp.readMessage({ binaryMessage: bytes });
        const { data } = await openpgp.decrypt({ message, decryptionKeys: _identityKey, format: 'binary' });
        return new Blob([data], { type: file.type });
    }

    async function driveUploadFiles(input) {
        const files = [...(input.files || [])];
        if (!files.length) return;
        input.value = '';
        let uploaded = 0;
        for (const file of files) {
            try { await driveUploadOne(file); uploaded++; }
            catch (e) { showToast(`Failed to upload ${file.name}: ${e.message}`, 'error'); }
        }
        if (uploaded) { showToast(`${uploaded} file(s) uploaded`, 'success'); await driveLoad(); }
    }

    // Drag and drop
    document.addEventListener('DOMContentLoaded', () => {
        const drivePage = document.getElementById('page-drive');
        if (!drivePage) return;
        drivePage.addEventListener('dragover', e => {
            e.preventDefault();
            const overlay = document.getElementById('drive-drop-overlay');
            if (overlay) { overlay.style.display = 'flex'; overlay.style.position = 'absolute'; }
        });
        drivePage.addEventListener('dragleave', e => {
            if (!drivePage.contains(e.relatedTarget)) {
                document.getElementById('drive-drop-overlay').style.display = 'none';
            }
        });
        drivePage.addEventListener('drop', async e => {
            e.preventDefault();
            document.getElementById('drive-drop-overlay').style.display = 'none';
            const files = [...e.dataTransfer.files];
            if (!files.length || !_sessionApiKey) return;
            let uploaded = 0;
            for (const file of files) {
                try { await driveUploadOne(file); uploaded++; }
                catch (e) { showToast(`Failed: ${file.name}: ${e.message}`, 'error'); }
            }
            if (uploaded) { showToast(`${uploaded} file(s) uploaded`, 'success'); await driveLoad(); }
        });
    });

    let _drivePreviewUrl = null;

    async function driveOpenPreview(file) {
        _drivePreviewFile = file;
        document.getElementById('drive-preview-name').innerText = file.name + (file.sealed ? '  🔒' : '');
        const body = document.getElementById('drive-preview-body');
        const dlLink = document.getElementById('drive-preview-download');
        dlLink.removeAttribute('href');
        body.innerHTML = '<div style="color:var(--text-secondary);font-size:0.8rem;">Opening…</div>';
        document.getElementById('drive-preview-modal').style.display = 'flex';
        let blob;
        try { blob = await driveFetchPlain(file); }
        catch (e) {
            if (_drivePreviewFile !== file) return;
            body.innerHTML = `<div style="text-align:center;color:#f87171;font-size:0.85rem;">${escapeHtml(e.message)}</div>`;
            return;
        }
        if (_drivePreviewFile !== file) return; // closed or another file opened meanwhile
        if (_drivePreviewUrl) URL.revokeObjectURL(_drivePreviewUrl);
        const fileUrl = _drivePreviewUrl = URL.createObjectURL(blob);
        dlLink.href = fileUrl;
        dlLink.download = file.name;
        if (file.type.startsWith('image/') && file.type !== 'image/svg+xml') {
            body.innerHTML = `<img src="${fileUrl}" style="max-width:100%;max-height:60vh;object-fit:contain;border-radius:4px;">`;
        } else if (file.type === 'application/pdf') {
            body.innerHTML = `<iframe src="${fileUrl}" style="width:100%;height:60vh;border:none;border-radius:4px;"></iframe>`;
        } else if (file.type.startsWith('audio/')) {
            body.innerHTML = `<audio controls src="${fileUrl}" style="width:100%;"></audio>`;
        } else if (file.type.startsWith('video/')) {
            body.innerHTML = `<video controls src="${fileUrl}" style="max-width:100%;max-height:60vh;border-radius:4px;"></video>`;
        } else if (file.type.startsWith('text/')) {
            const t = await blob.text();
            body.innerHTML = `<pre style="color:#e0e0e0;font-size:0.8rem;white-space:pre-wrap;word-break:break-all;text-align:left;max-height:60vh;overflow:auto;padding:16px;background:rgba(0,0,0,0.3);border-radius:4px;width:100%;">${escapeHtml(t.slice(0, 50000))}</pre>`;
        } else {
            body.innerHTML = `<div style="text-align:center;color:var(--text-secondary);">
                <div style="font-size:3rem;margin-bottom:16px;">${driveIcon(file.type)}</div>
                <div style="font-size:0.9rem;color:#fff;">${escapeHtml(file.name)}</div>
                <div style="font-size:0.75rem;margin-top:8px;">${driveFmt(file.size)} · ${escapeHtml(file.type)}</div>
            </div>`;
        }
    }

    function driveClosePreview() {
        _drivePreviewFile = null;
        if (_drivePreviewUrl) { URL.revokeObjectURL(_drivePreviewUrl); _drivePreviewUrl = null; }
        document.getElementById('drive-preview-modal').style.display = 'none';
        document.getElementById('drive-preview-body').innerHTML = '';
    }

    async function driveDeleteFile(file) {
        if (!file || !confirm(`Delete "${file.name}"? This cannot be undone.`)) return;
        driveClosePreview();
        try {
            await callApi(`/v1/files/${encodeURIComponent(file.key)}`, { method: 'DELETE' });
            showToast(`${file.name} deleted`, 'success');
            await driveLoad();
        } catch (e) { showToast('Delete failed: ' + e.message, 'error'); }
    }

    document.addEventListener('keydown', e => {
        if (e.key === 'Escape' && _drivePreviewFile) driveClosePreview();
    });
    
