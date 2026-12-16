'use strict';

(() => {
    const $ = id => document.getElementById(id);
    const el = {
        back: $('volver-button'), logout: $('logout-button'), club: $('club-name'),
        status: $('firma-status'), refresh: $('actualizar-button'), admin: $('administracion-firmas'),
        badge: $('firma-badge'), empty: $('firma-empty'), details: $('firma-details'),
        president: $('firma-president'), date: $('firma-date'), actor: $('firma-actor'),
        usage: $('firma-usage'), image: $('firma-image'), private: $('firma-private'),
        revokeOpen: $('revocar-abrir'), revokeForm: $('revocar-form'), revokeReason: $('revocar-motivo'),
        revokeCancel: $('revocar-cancelar'), revokeConfirm: $('revocar-confirmar'),
        registerHeading: $('registrar-heading'), currentPresident: $('president-current'),
        presidentBlocked: $('president-blocked'), replaceNotice: $('replace-notice'),
        form: $('firma-form'), file: $('firma-file'), previewBox: $('preview-box'), preview: $('firma-preview'),
        evidence: $('firma-evidence'), consent: $('firma-consent'), clear: $('firma-cancelar'), submit: $('firma-submit'),
        historyBody: $('historial-body'), historyStatus: $('historial-status'), historyPage: $('historial-page'),
        prev: $('historial-anterior'), next: $('historial-siguiente')
    };
    const FORMAT = new Intl.DateTimeFormat('es-ES', { dateStyle: 'medium', timeStyle: 'short' });
    const LIMIT = 25;
    const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
    let active = null, club = null, busy = false, ready = false, historyBusy = false;
    let offset = 0, pageLength = 0, previewUrl = null;
    const initial = session();

    function session() {
        return {
            username: localStorage.getItem('username') || '',
            clubCode: localStorage.getItem('clubCode') || '',
            role: localStorage.getItem('role') || '',
            token: localStorage.getItem('accessToken') || ''
        };
    }

    function allowed(s) {
        return !!s.username && !!s.token && s.role === 'lider' && !!s.clubCode && s.clubCode.toUpperCase() !== 'SUPERADMIN';
    }

    function sameSession() {
        const s = session();
        return allowed(s) && s.username === initial.username && s.clubCode === initial.clubCode && s.token === initial.token;
    }

    function requireSameSession() {
        if (!sameSession()) throw new Error('La sesión ha cambiado. Vuelve a abrir la sección.');
    }

    function status(message, type = '') {
        el.status.textContent = message;
        el.status.className = 'status' + (type ? ' ' + type : '');
    }

    function date(value) {
        if (!value) return '—';
        const d = new Date(value);
        return Number.isNaN(d.getTime()) ? '—' : FORMAT.format(d);
    }

    function signatureId(f) { return f ? f.id : null; }
    function hasPresident(c) { return !!(c && String(c.nom_presidente || '').trim() && String(c.dni_presidente || '').trim()); }
    function presidentKey(c) { return JSON.stringify([c?.club_code, c?.nom_presidente || '', c?.dni_presidente || '']); }

    function clearPreview() {
        if (previewUrl) URL.revokeObjectURL(previewUrl);
        previewUrl = null;
        el.preview.removeAttribute('src');
        el.previewBox.hidden = true;
    }

    function clearForm() {
        el.form.reset();
        clearPreview();
        updateControls();
    }

    function closeRevoke() {
        el.revokeForm.reset();
        el.revokeForm.hidden = true;
        updateControls();
    }

    function validFile(file) {
        return !!file && ['image/png','image/jpeg'].includes(file.type) && file.size > 0 && file.size <= 2 * 1024 * 1024;
    }

    function updateControls() {
        const edit = ready && !busy && !historyBusy && sameSession() && hasPresident(club);
        const revocation = ready && !busy && !historyBusy && sameSession() && !!active;
        el.file.disabled = !edit;
        el.evidence.disabled = !edit;
        el.consent.disabled = !edit;
        el.clear.disabled = !edit;
        el.submit.disabled = !edit || !validFile(el.file.files[0]) || !el.evidence.value.trim() || !el.consent.checked;
        el.revokeOpen.disabled = !revocation;
        el.revokeConfirm.disabled = !revocation || !el.revokeReason.value.trim();
        el.revokeReason.disabled = !revocation;
        el.revokeCancel.disabled = busy;
        el.refresh.disabled = busy || historyBusy;
        el.prev.disabled = busy || historyBusy || !ready || offset === 0;
        el.next.disabled = busy || historyBusy || !ready || pageLength < LIMIT;
    }

    function renderCurrent() {
        el.admin.hidden = !ready;
        if (!ready) return;
        el.club.textContent = club.club_name || club.club_code;
        el.currentPresident.textContent = club.nom_presidente || 'Sin configurar';
        el.presidentBlocked.hidden = hasPresident(club);
        el.replaceNotice.hidden = !active;
        el.empty.hidden = !!active;
        el.details.hidden = !active;
        el.private.hidden = !active;
        el.revokeOpen.hidden = !active;
        el.registerHeading.textContent = active ? 'Sustituir firma' : 'Registrar firma';
        el.submit.textContent = active ? 'Autorizar y sustituir' : 'Autorizar firma';
        if (!active) {
            el.badge.textContent = 'Sin firma';
            el.badge.className = 'state off';
            closeRevoke();
        } else {
            const usable = active.imagen_disponible === true && active.autoriza_hojas_gastos === true;
            el.badge.textContent = usable ? 'Vigente' : 'No disponible para hojas';
            el.badge.className = usable ? 'state' : 'state warning';
            el.president.textContent = active.president_name || '—';
            el.date.textContent = date(active.autorizado_at);
            el.actor.textContent = active.registrado_por || '—';
            el.usage.textContent = active.autoriza_hojas_gastos ? 'Hojas de gastos' : 'No autoriza hojas de gastos';
            el.image.textContent = active.imagen_disponible ? 'Disponible en almacenamiento privado' : 'No disponible. Registra una nueva firma.';
        }
        updateControls();
    }

    async function request(url, options = {}) {
        requireSameSession();
        const headers = window.AuthUtils.getAuthHeaders({
            extraHeaders: options.json ? { 'Content-Type': 'application/json' } : {}
        });
        // No se fija Content-Type manualmente en las subidas FormData.
        const response = await fetch(url, {
            method: options.method || 'GET',
            headers, cache: 'no-store',
            ...(options.body ? { body: options.json ? JSON.stringify(options.body) : options.body } : {})
        });
        requireSameSession();
        if (response.status === 401) {
            window.AuthUtils.handleAuthFailure(response);
            throw new Error('La sesión ha expirado.');
        }
        const data = await response.json().catch(() => null);
        if (!response.ok) {
            const error = new Error(data?.message || 'No se pudo completar la operación.');
            error.status = response.status;
            error.code = data?.code;
            throw error;
        }
        if (!data || typeof data !== 'object') throw new Error('Respuesta no válida del servidor.');
        return data;
    }

    async function readCurrent() {
        // La consulta de firma es la autorización del servidor. No basta el rol local.
        const result = await request('/api/firmas/vigente');
        if (result.estado !== 'OK' || result.club_code !== initial.clubCode ||
            !Object.hasOwn(result, 'firma') ||
            (result.firma !== null && (!result.firma || !UUID.test(String(result.firma.id || ''))))) {
            throw new Error('No se pudo verificar la firma de tu club.');
        }
        const currentClub = await request('/api/clubs/me');
        if (currentClub.club_code !== initial.clubCode) throw new Error('No se pudo verificar el club de la sesión.');
        return { current: result.firma, currentClub };
    }

    function makeCell(row, value) {
        const cell = document.createElement('td');
        cell.textContent = value;
        row.appendChild(cell);
    }

    async function loadHistory(newOffset = 0) {
        if (historyBusy || !ready) return;
        historyBusy = true;
        updateControls();
        el.historyStatus.textContent = 'Cargando historial…';
        try {
            const data = await request('/api/firmas/historial?limit=' + LIMIT + '&offset=' + newOffset);
            if (data.estado !== 'OK' || data.club_code !== initial.clubCode || !Array.isArray(data.historial)) {
                throw new Error('No se pudo verificar el historial del club.');
            }
            offset = newOffset;
            pageLength = data.historial.length;
            el.historyBody.replaceChildren();
            for (const f of data.historial) {
                const row = document.createElement('tr');
                makeCell(row, f.president_name || '—');
                makeCell(row, date(f.autorizado_at));
                makeCell(row, f.registrado_por || '—');
                makeCell(row, f.revocado_at ? 'Revocada' : 'No revocada');
                makeCell(row, f.revocado_at ? date(f.revocado_at) + ' · ' + (f.revocado_por || f.tipo_revocacion || '—') : '—');
                el.historyBody.appendChild(row);
            }
            el.historyPage.textContent = 'Página ' + (Math.floor(offset / LIMIT) + 1);
            el.historyStatus.textContent = pageLength ? '' : 'No hay autorizaciones en esta página.';
        } catch (error) {
            el.historyBody.replaceChildren();
            pageLength = 0;
            el.historyStatus.textContent = error.message || 'No se pudo cargar el historial.';
        } finally {
            historyBusy = false;
            updateControls();
        }
    }

    async function refreshCurrent() {
        // Mantener bloqueadas las acciones hasta recibir el nuevo estado autorizado.
        ready = false;
        el.admin.hidden = true;
        updateControls();
        try {
            const data = await readCurrent();
            active = data.current;
            club = data.currentClub;
            ready = true;
            renderCurrent();
            await loadHistory(0);
        } catch (error) {
            ready = false;
            active = null;
            club = null;
            el.admin.hidden = true;
            el.historyBody.replaceChildren();
            status(error.message || 'No se pudo cargar la autorización.', 'error');
            throw error;
        }
    }

    async function refresh() {
        if (busy || historyBusy) return;
        busy = true;
        el.refresh.hidden = false;
        updateControls();
        status('Actualizando información…');
        clearForm();
        closeRevoke();
        try {
            await refreshCurrent();
            status('');
        } catch (_) {
            // refreshCurrent ya informa del error.
        } finally {
            busy = false;
            updateControls();
        }
    }

    el.back.addEventListener('click', () => {
        const name = localStorage.getItem('username') || '';
        window.location.href = name ? 'interfaz_personalizada.html?nombre=' + encodeURIComponent(name) : 'nueva_interfaz_inicio_sesion.html';
    });
    el.logout.addEventListener('click', () => {
        if (window.confirm('¿Quieres cerrar sesión?')) window.AuthUtils.logout();
    });
    el.refresh.addEventListener('click', refresh);
    el.prev.addEventListener('click', () => loadHistory(Math.max(0, offset - LIMIT)));
    el.next.addEventListener('click', () => loadHistory(offset + LIMIT));

    el.file.addEventListener('change', () => {
        clearPreview();
        const file = el.file.files[0];
        if (file && !validFile(file)) {
            el.file.value = '';
            status('Selecciona un archivo PNG o JPEG válido de hasta 2 MB.', 'error');
        } else if (file) {
            previewUrl = URL.createObjectURL(file);
            el.preview.src = previewUrl;
            el.previewBox.hidden = false;
            status('');
        }
        updateControls();
    });
    el.preview.addEventListener('error', () => {
        if (!previewUrl) return;
        clearPreview();
        el.file.value = '';
        status('No se puede visualizar esta imagen. Selecciona un PNG o JPEG válido.', 'error');
        updateControls();
    });
    el.evidence.addEventListener('input', updateControls);
    el.consent.addEventListener('change', updateControls);
    el.clear.addEventListener('click', () => { clearForm(); status(''); });
    el.revokeReason.addEventListener('input', updateControls);
    el.revokeOpen.addEventListener('click', () => {
        el.revokeForm.hidden = false;
        el.revokeReason.focus();
    });
    el.revokeCancel.addEventListener('click', closeRevoke);

    async function reportAndRefresh(message, type) {
        try {
            await refreshCurrent();
            status(message, type);
        } catch (error) {
            status(message + ' No se pudo actualizar la información: ' + error.message, type === 'success' ? 'warning' : 'error');
        }
    }

    el.form.addEventListener('submit', async event => {
        event.preventDefault();
        if (busy || historyBusy || !ready || !sameSession() || !hasPresident(club)) return;
        const file = el.file.files[0], evidence = el.evidence.value.trim();
        if (!validFile(file) || !evidence || evidence.length > 2000 || !el.consent.checked) return;
        const expected = signatureId(active);
        const president = presidentKey(club);
        const message = (expected ? '¿Autorizar la nueva firma y revocar la anterior?' : '¿Autorizar esta firma?') +
            '\nPresidente: ' + club.nom_presidente + '\nUso: hojas de gastos del club.';
        if (!window.confirm(message)) return;
        busy = true;
        updateControls();
        let uploaded = false;
        try {
            status('Comprobando el estado de la autorización…');
            let current = await readCurrent();
            if (signatureId(current.current) !== expected || presidentKey(current.currentClub) !== president) {
                throw new Error('La firma vigente o el presidente han cambiado. Revisa la información y confirma de nuevo.');
            }
            status('Subiendo y validando la imagen…');
            const body = new FormData();
            body.append('firma', file);
            const upload = await request('/api/firmas/subidas', { method: 'POST', body });
            uploaded = true;
            if (!UUID.test(String(upload.operacionId || ''))) throw new Error('No se pudo verificar la operación de subida.');
            current = await readCurrent();
            if (signatureId(current.current) !== expected || presidentKey(current.currentClub) !== president) {
                throw new Error('La firma vigente o el presidente han cambiado. La imagen subida no se autorizará.');
            }
            status('Registrando la autorización…');
            const result = await request('/api/firmas/vincular', {
                method: 'POST', json: true,
                body: { operacionId: upload.operacionId, evidencia: evidence, firmaAnteriorEsperada: expected }
            });
            if (result.firmaId !== upload.operacionId) throw new Error('No se pudo confirmar la autorización. Actualiza la información.');
            clearForm();
            closeRevoke();
            await reportAndRefresh('Firma autorizada para hojas de gastos.', 'success');
        } catch (error) {
            clearForm();
            closeRevoke();
            const suffix = uploaded ? ' Si la subida no quedó vinculada, se limpiará al caducar. No se realizará un nuevo intento automáticamente.' : '';
            await reportAndRefresh((error.message || 'No se pudo registrar la firma.') + suffix, 'error');
        } finally {
            busy = false;
            updateControls();
        }
    });

    el.revokeForm.addEventListener('submit', async event => {
        event.preventDefault();
        if (busy || historyBusy || !ready || !active || !sameSession()) return;
        const motivo = el.revokeReason.value.trim(), expected = signatureId(active);
        if (!motivo || motivo.length > 1000) return;
        if (!window.confirm('¿Revocar la firma vigente? No podrá utilizarse en nuevas hojas de gastos.')) return;
        busy = true;
        updateControls();
        try {
            status('Revocando la autorización…');
            const result = await request('/api/firmas/revocar', { method: 'POST', json: true, body: { firmaId: expected, motivo } });
            if (result.estado !== 'OK' || result.firma_id !== expected) throw new Error('No se pudo confirmar la revocación.');
            closeRevoke();
            clearForm();
            await reportAndRefresh('Firma revocada. La imagen queda pendiente de limpieza segura.', 'success');
        } catch (error) {
            closeRevoke();
            clearForm();
            await reportAndRefresh(error.message || 'No se pudo revocar la firma.', 'error');
        } finally {
            busy = false;
            updateControls();
        }
    });

    window.addEventListener('pagehide', clearPreview);
    window.addEventListener('storage', () => {
        if (sameSession()) return;
        ready = false;
        clearForm();
        closeRevoke();
        el.admin.hidden = true;
        el.refresh.hidden = true;
        status('La sesión ha cambiado. Vuelve al menú o inicia sesión de nuevo.', 'error');
    });

    if (!window.AuthUtils || !allowed(initial)) {
        el.club.textContent = 'Acceso restringido';
        status('Esta sección está reservada a los líderes de cada club.', 'error');
        return;
    }
    refresh();
})();
