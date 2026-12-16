'use strict';

(() => {
    const auth = window.AuthUtils;
    const loginPath = 'nueva_interfaz_inicio_sesion.html';
    const $ = id => document.getElementById(id);
    const content = $('dashboard-content');
    const status = $('dashboard-status');
    const profile = $('perfil-button');
    const roles = { lider: 'Líder', administrador: 'Administrador', voluntario: 'Voluntario' };

    function session() {
        return {
            username: localStorage.getItem('username') || '',
            role: localStorage.getItem('role') || '',
            clubCode: localStorage.getItem('clubCode') || '',
            token: localStorage.getItem('accessToken') || ''
        };
    }

    function readUser(s) {
        for (const key of ['usuario', s.username]) {
            try {
                const candidate = JSON.parse(localStorage.getItem(key) || 'null');
                if (candidate && candidate.username === s.username && candidate.role === s.role &&
                    (candidate.clubCode || candidate.clubcode) === s.clubCode) return candidate;
            } catch (_) { /* Ignore malformed session cache. */ }
        }
        return null;
    }

    function showStatus(message) {
        status.textContent = message;
        status.hidden = !message;
    }

    function hideMenu() {
        content.hidden = true;
        profile.hidden = true;
    }

    if (!auth || !auth.ensureAuthenticatedRoute({ loginPath })) return;
    const initial = session();
    const user = readUser(initial);
    if (!initial.username || !initial.clubCode || !initial.token || !Object.hasOwn(roles, initial.role) || !user) {
        auth.logout({ loginPath, message: 'No se pudo identificar la sesión. Inicia sesión de nuevo.' });
        return;
    }

    function sameSession() {
        const s = session();
        return s.username === initial.username && s.role === initial.role && s.clubCode === initial.clubCode && s.token === initial.token;
    }

    // La identidad procede de la sesión, nunca del parámetro nombre de la URL.
    const currentURL = new URL(window.location.href);
    if (currentURL.searchParams.get('nombre') !== initial.username) {
        currentURL.searchParams.set('nombre', initial.username);
        history.replaceState(null, '', currentURL);
    }

    const name = (typeof user.fullName === 'string' && user.fullName.trim()) || initial.username;
    const initialsFor = value => String(value).trim().split(/\s+/).filter(Boolean).slice(0, 2).map(part => Array.from(part)[0].toUpperCase()).join('');
    const initials = initialsFor(name);
    const isLeader = initial.role === 'lider';
    const isManager = isLeader || initial.role === 'administrador';
    const isSuperadmin = initial.clubCode.toUpperCase() === 'SUPERADMIN';
    const roleLabel = isLeader && isSuperadmin ? 'Superadministrador' : roles[initial.role];
    $('account-name').textContent = name;
    $('account-avatar').textContent = initials;
    profile.setAttribute('aria-label', 'Mi perfil: ' + name);
    $('welcome-message').textContent = 'Club ' + initial.clubCode;
    $('club-fallback').textContent = initialsFor(initial.clubCode.replace(/[_-]/g, ' ')) || 'GD';
    $('club-message').textContent = roleLabel + ' · ' + initial.username;
    $('panel-label').textContent = initial.role === 'voluntario' ? 'Mi espacio' : 'Panel del club';
    $('areas-heading').textContent = initial.role === 'voluntario' ? 'Mis accesos' : 'Áreas de gestión';

    const withUser = page => page + '?nombre=' + encodeURIComponent(initial.username);
    const items = [
        ['perfil-button', true, withUser('editar_perfil.html')],
        // El formulario personal de fin de mes debe ser visible exclusivamente al voluntario.
        ['formulario-fin-mes-button', initial.role === 'voluntario', withUser('formularios.html')],
        ['view-users-button', isManager, withUser('ver_usuarios.html')],
        ['view-forms-button', isManager, withUser('visualizar_formularios.html')],
        ['ver-gastos-button', isManager, withUser('ver_gastos.html')],
        ['hojas-button', isLeader, withUser('hojas.html')],
        ['configuracion-economica-button', isLeader, 'configuracion_economica.html'],
        ['firmas-autorizadas-button', isLeader && !isSuperadmin, 'firmas_autorizadas.html'],
        ['gestion-button', isLeader && initial.clubCode === '82801', 'registro.html']
    ];

    for (const [id, allowed, href] of items) {
        const item = $(id);
        item.hidden = !allowed;
        if (!allowed) {
            item.removeAttribute('href');
            continue;
        }
        item.href = href;
        item.addEventListener('click', event => {
            if (!sameSession()) {
                event.preventDefault();
                hideMenu();
                showStatus('La sesión ha cambiado. Vuelve a iniciar sesión.');
            }
        });
    }
    for (const group of document.querySelectorAll('.area')) {
        group.hidden = !group.querySelector('.tile:not([hidden])');
    }
    content.hidden = false;

    // Mantener los colores del club sin aplicar reglas globales a otras pantallas.
    const hex = (value, fallback) => typeof value === 'string' && /^#[0-9a-f]{6}$/i.test(value) ? value : fallback;
    function contrastSafeColor(color) {
        const channels = [1,3,5].map(i => parseInt(color.slice(i,i+2),16));
        // Limitar luminancia para que el texto blanco del encabezado siga siendo legible.
        function lum(rgb) {
            return rgb.map(v => v/255).map(v => v <= .04045 ? v/12.92 : ((v+.055)/1.055)**2.4)
                .reduce((sum,value,i) => sum + value*[.2126,.7152,.0722][i],0);
        }
        let result = channels;
        while (lum(result) > .17) result = result.map(n => Math.floor(n*.92));
        return '#' + result.map(n => n.toString(16).padStart(2,'0')).join('');
    }

    async function loadClub() {
        try {
            const response = await fetch('/api/clubs/me', { headers: auth.getAuthHeaders(), cache: 'no-store' });
            if (!sameSession()) return;
            if (response.status === 401 || response.status === 403) {
                hideMenu();
                auth.handleAuthFailure(response, { loginPath });
                return;
            }
            if (!response.ok) throw new Error('No se pudo consultar el club.');
            const club = await response.json();
            if (!sameSession()) return;
            if (!club || club.club_code !== initial.clubCode) {
                hideMenu();
                showStatus('No se pudo verificar el club de esta sesión. Vuelve a iniciar sesión.');
                return;
            }
            $('welcome-message').textContent = club.club_name || ('Club ' + initial.clubCode);
            $('club-fallback').textContent = initialsFor(club.club_name || initial.clubCode) || 'GD';
            const root = document.documentElement;
            // En un tema claro se oscurecen únicamente los tonos del encabezado, no se cambian datos del club.
            root.style.setProperty('--primary', contrastSafeColor(hex(club.color_primary, '#004d40')));
            root.style.setProperty('--secondary', contrastSafeColor(hex(club.color_secondary, '#1b5e20')));
            root.style.setProperty('--accent', hex(club.accent_color, '#26a69a'));
            const shield = $('club-shield'), fallback = $('club-fallback');
            if (typeof club.shield_url === 'string' && club.shield_url) {
                try {
                    const image = new URL(club.shield_url, window.location.origin);
                    if (image.protocol !== 'https:' && image.protocol !== 'http:') return;
                    shield.referrerPolicy = 'no-referrer';
                    shield.addEventListener('load', () => { if (sameSession()) { shield.hidden = false; fallback.hidden = true; } }, { once: true });
                    shield.addEventListener('error', () => { shield.hidden = true; fallback.hidden = false; }, { once: true });
                    shield.src = image.href;
                } catch (_) { /* Keep the fallback logo. */ }
            }
        } catch (error) {
            if (sameSession()) showStatus('No se ha podido cargar el nombre y el escudo del club. Los accesos siguen disponibles.');
        }
    }

    $('logout-button').addEventListener('click', async () => {
        const accepted = await auth.confirmDialog('¿Quieres cerrar la sesión de GestDeVol?', {
            title: 'Cerrar sesión', confirmText: 'Cerrar sesión', cancelText: 'Cancelar', danger: true
        });
        if (accepted && sameSession()) auth.logout({ loginPath });
    });

    window.addEventListener('storage', () => {
        if (!sameSession()) {
            hideMenu();
            // Evitar que se conserve visible el nombre o escudo de un club de la sesión anterior.
            $('welcome-message').textContent = 'GestDeVol';
            $('club-message').textContent = '';
            $('club-shield').hidden = true;
            $('club-shield').removeAttribute('src');
            $('club-fallback').hidden = false;
            $('club-fallback').textContent = 'GD';
            showStatus('La sesión ha cambiado. Vuelve a iniciar sesión.');
        }
    });
    loadClub();
})();
