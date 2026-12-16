'use strict';
// Navegación y aspecto compartidos. No modifica las operaciones de cada pantalla.
(() => {
    const auth = window.AuthUtils;
    const username = localStorage.getItem('username') || '';
    const clubCode = localStorage.getItem('clubCode') || '';
    const token = localStorage.getItem('accessToken') || '';
    document.querySelectorAll('[data-gd-home]').forEach(link => {
        if (username) link.href = 'interfaz_personalizada.html?nombre=' + encodeURIComponent(username);
    });
    const logout = document.getElementById('logout-button');
    if (!auth) return;
    if (logout && !logout.hasAttribute('data-gd-native-logout')) logout.addEventListener('click', async () => {
        const accepted = await auth.confirmDialog('¿Quieres cerrar la sesión?', {
            title: 'Cerrar sesión', confirmText: 'Cerrar sesión', cancelText: 'Cancelar', danger: true
        });
        if (accepted) auth.logout({ loginPath: 'nueva_interfaz_inicio_sesion.html' });
    });
    const context = document.getElementById('gd-club-name');
    if (!context || !username || !clubCode || !token) return;
    context.textContent = clubCode;
    // Identidad y colores del club, sin aplicar estilos de fondo de la plantilla anterior.
    const safeColor = color => typeof color === 'string' && /^#[0-9a-f]{6}$/i.test(color);
    (async () => {
        try {
            const response = await fetch('/api/clubs/me', { headers: auth.getAuthHeaders() });
            if (!response.ok) return;
            const club = await response.json();
            if (localStorage.getItem('accessToken') !== token || localStorage.getItem('clubCode') !== clubCode ||
                club.club_code !== clubCode) return;
            context.textContent = club.club_name || clubCode;
            if (safeColor(club.color_primary)) document.body.style.setProperty('--gd-club-primary', club.color_primary);
            if (safeColor(club.color_secondary)) document.body.style.setProperty('--gd-club-secondary', club.color_secondary);
        } catch (_) { /* La decoración nunca debe impedir el uso de la pantalla. */ }
    })();
})();
