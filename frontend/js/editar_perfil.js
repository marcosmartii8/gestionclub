document.addEventListener('DOMContentLoaded', async function() {
    const params = new URLSearchParams(window.location.search);
    const originalUsername = params.get('nombre');
    const referrer = params.get('referrer');
    const from = params.get('from'); // nuevo parámetro para detectar origen

    if (!originalUsername) {
        alert('Error: Usuario no identificado.');
        window.location.href = 'index.html';
        return;
    }

    let userData = {};

    function getAuthHeaders(extraHeaders = {}) {
        if (window.AuthUtils && typeof window.AuthUtils.getAuthHeaders === 'function') {
            return window.AuthUtils.getAuthHeaders({ userHint: originalUsername, extraHeaders });
        }

        return { ...extraHeaders };
    }

    // Obtener los datos del perfil exclusivamente desde el servidor.
const saveButton = document.getElementById('save-btn');
saveButton.disabled = true;

try {
    const res = await fetch(
        `/api/users/${encodeURIComponent(originalUsername)}`,
        {
            headers: getAuthHeaders()
        }
    );

    if (!res.ok) {
        const error = await res.json().catch(() => ({}));

        throw new Error(
            error.error ||
            error.message ||
            'No se ha podido cargar el perfil'
        );
    }

    userData = await res.json();

    if (!userData || userData.username !== originalUsername) {
        throw new Error('Los datos del usuario no son válidos');
    }

    saveButton.disabled = false;

} catch (err) {
    alert('Error al cargar el perfil: ' + err.message);

    document.querySelectorAll('#username, #full-name, #email, #dni, #address, #phone, #km, #club-code, #role')
        .forEach(input => {
            input.disabled = true;
        });

    document.querySelector('.button-back').onclick = function() {
        window.history.back();
    };

    return;
}

    document.getElementById('profile-title').textContent = 'Mi perfil';
    document.getElementById('username').value = userData.username || originalUsername || '';
    document.getElementById('full-name').value = userData.fullName || userData.fullname || '';
    document.getElementById('email').value = userData.email || '';
    document.getElementById('dni').value = userData.dni || '';
    document.getElementById('address').value = userData.address || '';
    document.getElementById('phone').value = userData.phone || '';
    document.getElementById('km').value = userData.km ?? '';
    document.getElementById('city').value = userData.city || '';
    document.getElementById('postal-code').value = userData.postalCode || '';
    document.getElementById('club-code').value = userData.clubCode || userData.clubcode || '';
    document.getElementById('role').value = userData.role || '';

    const currentRole = String(userData.role || '').toLowerCase();
    const currentUsername = String(userData.username || '');
    const clubSection = document.getElementById('institutional-club-section');

    if (clubSection && currentRole === 'lider' && currentUsername !== 'superadmin') {
        try {
            const clubResponse = await fetch('/api/clubs/me', {
                headers: getAuthHeaders()
            });
            if (clubResponse.ok) {
                const club = await clubResponse.json();
                clubSection.style.display = 'block';
                document.getElementById('club-name').value = club.club_name || '';
                document.getElementById('club-legal-name').value = club.legal_name || '';
                document.getElementById('club-registered-address').value = club.registered_address || '';
                document.getElementById('club-registry-name').value = club.registry_name || '';
                document.getElementById('club-registry-section').value = club.registry_section || '';
                document.getElementById('club-registry-number').value = club.registry_number || '';
                document.getElementById('club-registry-date').value = club.registry_date || '';
                document.getElementById('club-signature-city').value = club.signature_city || '';
                document.getElementById('club-president').value = club.nom_presidente || '';
                document.getElementById('club-president-dni').value = club.dni_presidente || '';
                iniciarValidacionAcuerdo(clubSection);

                document.getElementById('save-club-institutional-btn').onclick = async function() {
                    const saveClubButton = this;
                    saveClubButton.disabled = true;
                    try {
                        const response = await fetch(
                            `/api/clubs/${encodeURIComponent(userData.clubCode)}`,
                            {
                                method: 'PATCH',
                                headers: getAuthHeaders({ 'Content-Type': 'application/json' }),
                                body: JSON.stringify({
                                    club_name: document.getElementById('club-name').value,
                                    legal_name: document.getElementById('club-legal-name').value,
                                    registered_address: document.getElementById('club-registered-address').value,
                                    registry_name: document.getElementById('club-registry-name').value,
                                    registry_section: document.getElementById('club-registry-section').value,
                                    registry_number: document.getElementById('club-registry-number').value,
                                    registry_date: document.getElementById('club-registry-date').value,
                                    signature_city: document.getElementById('club-signature-city').value,
                                    nom_presidente: document.getElementById('club-president').value,
                                    dni_presidente: document.getElementById('club-president-dni').value
                                })
                            }
                        );
                        const result = await response.json().catch(() => ({}));
                        if (!response.ok) {
                            throw new Error(result.message || 'No se pudieron guardar los datos institucionales');
                        }
                        alert('Datos institucionales guardados correctamente.');
                    } catch (error) {
                        alert(error.message);
                    } finally {
                        saveClubButton.disabled = false;
                    }
                };
            }
        } catch (error) {
            console.error('Error cargando datos institucionales:', error);
        }
    }

    // Validación del modelo por el club, independiente del formulario de datos personales.
    function iniciarValidacionAcuerdo(seccionClub) {
        const version = '2026-12-22-v1';
        const seccion = document.createElement('section');
        seccion.id = 'validacion-acuerdo-section';
        seccion.className = 'profile-section';
        seccion.setAttribute('aria-labelledby', 'validacion-acuerdo-title');
        seccion.innerHTML = `
            <div class="section-heading">
                <div>
                    <h2 id="validacion-acuerdo-title">Acuerdo de voluntariado</h2>
                    <p>Revisa el modelo antes de autorizar su descarga para los voluntarios del club.</p>
                </div>
            </div>
            <p><a href="acuerdo_voluntariado_modelo.html" target="_blank" rel="noopener noreferrer">Consultar el modelo de acuerdo</a></p>
            <label style="display:flex;align-items:flex-start;gap:12px;cursor:pointer;margin:16px 0;">
                <input type="checkbox" id="validar-acuerdo-club" disabled
                    style="width:20px;height:20px;flex:0 0 20px;margin-top:3px;"
                    aria-describedby="validacion-acuerdo-nota validacion-acuerdo-estado">
                <span>Confirmo que el club ha revisado el modelo de acuerdo y facilita al voluntario la información adicional de protección de datos.</span>
            </label>
            <p id="validacion-acuerdo-nota" style="font-size:0.9em;">La confirmación es responsabilidad del club y no constituye una certificación jurídica de GestDeVol. Puedes desmarcarla para impedir nuevas descargas.</p>
            <p id="validacion-acuerdo-estado" role="status" aria-live="polite">Comprobando validación...</p>
            <button type="button" class="button-save" id="reintentar-validacion-acuerdo" hidden>Volver a comprobar</button>`;
        seccionClub.insertAdjacentElement('afterend', seccion);

        const casilla = seccion.querySelector('#validar-acuerdo-club');
        const estado = seccion.querySelector('#validacion-acuerdo-estado');
        const reintentar = seccion.querySelector('#reintentar-validacion-acuerdo');
        let confirmado = null;
        let pendiente = false;

        function mostrar(data) {
            if (data.version !== version || typeof data.validado !== 'boolean') {
                throw new Error('El modelo ha cambiado. Recarga la página.');
            }
            confirmado = data.validado;
            casilla.checked = confirmado;
            const fecha = data.registradoAt ? new Date(data.registradoAt).toLocaleString('es-ES') : '';
            estado.textContent = confirmado
                ? 'Validado: descarga permitida.' + (fecha ? ' Confirmación: ' + fecha : '')
                : 'No validado: descarga bloqueada.';
            casilla.disabled = false;
            reintentar.hidden = true;
        }

        async function consultar() {
            if (pendiente) return;
            pendiente = true;
            casilla.disabled = true;
            reintentar.hidden = true;
            try {
                const respuesta = await fetch('/api/acuerdo-voluntariado/validacion', {
                    headers: getAuthHeaders(), cache: 'no-store'
                });
                const data = await respuesta.json().catch(() => ({}));
                if (!respuesta.ok) throw new Error(data.message || 'No se pudo consultar la validación.');
                mostrar(data);
            } catch (error) {
                confirmado = null;
                casilla.checked = false;
                casilla.disabled = true;
                estado.textContent = 'No se ha podido confirmar el estado. ' + error.message;
                reintentar.hidden = false;
            } finally {
                pendiente = false;
            }
        }

        reintentar.onclick = consultar;
        casilla.addEventListener('change', async () => {
            if (pendiente || confirmado === null) return;
            const nuevo = casilla.checked;
            if (nuevo === confirmado) return;
            pendiente = true;
            casilla.checked = confirmado;
            casilla.disabled = true;
            estado.textContent = 'Guardando confirmación...';
            try {
                const respuesta = await fetch('/api/acuerdo-voluntariado/validacion', {
                    method: 'PATCH',
                    headers: getAuthHeaders({ 'Content-Type': 'application/json' }),
                    body: JSON.stringify({ version, validado: nuevo }),
                    cache: 'no-store'
                });
                const data = await respuesta.json().catch(() => ({}));
                if (!respuesta.ok) throw new Error(data.message || 'No se pudo guardar la confirmación.');
                mostrar(data);
            } catch (error) {
                // El cambio puede haberse guardado aunque se pierda la respuesta.
                // No afirmar un estado que no ha sido confirmado por el servidor.
                confirmado = null;
                casilla.checked = false;
                casilla.disabled = true;
                estado.textContent = 'No se ha podido confirmar el guardado. ' + error.message;
                reintentar.hidden = false;
            } finally {
                pendiente = false;
            }
        });
        consultar();
    }

    saveButton.onclick = async function() {
    const payload = {
        fullName: document.getElementById('full-name').value,
        email: document.getElementById('email').value,
        dni: document.getElementById('dni').value,
        address: document.getElementById('address').value,
        phone: document.getElementById('phone').value,
        km: document.getElementById('km').value,
        city: document.getElementById('city').value,
        postalCode: document.getElementById('postal-code').value
    };

    saveButton.disabled = true;

    try {
        const res = await fetch(
            `/api/users/${encodeURIComponent(originalUsername)}`,
            {
                method: 'PUT',
                headers: getAuthHeaders({
                    'Content-Type': 'application/json'
                }),
                body: JSON.stringify(payload)
            }
        );

        const data = await res.json().catch(() => null);

        if (!res.ok) {
            throw new Error(
                data?.error ||
                data?.message ||
                'Error guardando en servidor'
            );
        }

        if (!data?.user || data.user.username !== originalUsername) {
            alert('El servidor ha aceptado la petición, pero no se ha podido verificar el perfil actualizado. Recarga la página.');
            return;
        }

        userData = data.user;

        // Mantener únicamente los datos necesarios
        // para las interfaces que todavía usan localStorage.
        const localUser = {
            username: userData.username,
            fullName: userData.fullName ?? '',
            email: userData.email ?? '',
            dni: userData.dni ?? '',
            address: userData.address ?? '',
            city: userData.city ?? '',
            postalCode: userData.postalCode ?? '',
            km: userData.km ?? '',
            clubCode: userData.clubCode,
            role: userData.role
        };

        try {
            localStorage.setItem(
                originalUsername,
                JSON.stringify(localUser)
            );
        } catch (storageError) {
            alert('Datos guardados en el servidor, pero no se ha podido actualizar la copia local.');
            return;
        }

        alert('Datos guardados correctamente.');

    } catch (err) {
        alert('No se ha podido confirmar el guardado: ' + err.message);

    } finally {
        saveButton.disabled = false;
    }
};

    // Botón atrás
    document.querySelector('.button-back').onclick = function() {
        console.log('🔙 Botón atrás presionado');
        console.log('📍 Parámetro from:', from);
        console.log('📍 Parámetro referrer:', referrer);
        
        // Obtener el username del líder (del parámetro nombre en la URL)
        const leaderUsername = params.get('lider') || originalUsername;
        
        // Si viene de ver_usuarios, volver ahí
        if (from === 'ver_usuarios') {
            console.log('✅ Redirigiendo a ver_usuarios.html');
            window.location.href = `ver_usuarios.html?nombre=${encodeURIComponent(leaderUsername)}`;
        }
        // Si tiene referrer específico (gestión o ver usuarios legacy)
        else if (referrer === 'gestion_usuarios') {
            console.log('✅ Redirigiendo a gestion_usuarios.html');
            window.location.href = 'gestion_usuarios.html';
        } else if (referrer === 'ver_usuarios') {
            console.log('✅ Redirigiendo a ver_usuarios.html (legacy)');
            window.location.href = `ver_usuarios.html?nombre=${encodeURIComponent(leaderUsername)}`;
        } 
        // Por defecto, volver a interfaz personalizada
        else {
            console.log('✅ Redirigiendo a interfaz_personalizada.html');
            window.location.href = `interfaz_personalizada.html?nombre=${encodeURIComponent(originalUsername)}`;
        }
    };
    // ==========================================
    // NOTIFICACIONES PUSH - ESTADO DEL NAVEGADOR
    // ==========================================

    async function comprobarEstadoNotificaciones() {
        const status = document.getElementById('notification-status');
        const activar = document.getElementById('enable-notifications');
        const desactivar = document.getElementById('disable-notifications');

        if (!status || !activar || !desactivar) return;

        activar.disabled = true;
        desactivar.disabled = true;
        desactivar.hidden = true;

        // Comprobar compatibilidad
        if (
            !('serviceWorker' in navigator) ||
            !('PushManager' in window) ||
            !('Notification' in window)
        ) {
            status.textContent =
                'Este navegador no admite notificaciones push. En iPhone, instala GestDeVol en la pantalla de inicio.';
            return;
        }

        // Comprobar permisos
        if (Notification.permission === 'denied') {
            status.textContent =
                'Las notificaciones están bloqueadas. Puedes cambiar el permiso desde los ajustes del navegador.';
            return;
        }

        if (Notification.permission === 'default') {
    status.textContent =
        'Las notificaciones están desactivadas. Todavía no has concedido permiso.';

    activar.disabled = false;
    return;
}

        // Comprobar si existe una suscripción push
        try {
            const registration = await navigator.serviceWorker.ready;
            const subscription = await registration.pushManager.getSubscription();

            if (subscription) {
    const respuesta = await fetch(
        `/api/push/subscription?endpoint=${encodeURIComponent(subscription.endpoint)}`,
        {
            headers: getAuthHeaders()
        }
    );

    if (!respuesta.ok) {
        throw new Error(`Error consultando suscripción: HTTP ${respuesta.status}`);
    }

    const datos = await respuesta.json();

    if (datos.subscribed) {
        status.textContent = '✅ Notificaciones activadas en este dispositivo.';
        activar.disabled = true;
        desactivar.hidden = false;
        desactivar.disabled = false;
    } else {
        status.textContent =
            'Este dispositivo todavía no está registrado en GestDeVol.';
        activar.disabled = false;
    }
} else {
    status.textContent =
        'Permiso concedido. Pulsa Activar notificaciones para registrar este dispositivo.';

    activar.disabled = false;
}
        } catch (error) {
            console.error('Error comprobando notificaciones:', error);
            status.textContent =
                'No se ha podido comprobar el estado de las notificaciones.';
        }
    }
        // Solicitar permiso al pulsar Activar notificaciones
    const botonActivar = document.getElementById('enable-notifications');

    if (botonActivar) {
        botonActivar.addEventListener('click', async () => {
            const status = document.getElementById('notification-status');

            botonActivar.disabled = true;

            try {
                const permiso = await Notification.requestPermission();

                if (permiso === 'granted') {
    status.textContent = 'Registrando dispositivo...';

    const respuestaClave = await fetch('/api/push/public-key');

    if (!respuestaClave.ok) {
        throw new Error('No se pudo obtener la clave VAPID');
    }

    const { publicKey } = await respuestaClave.json();

    const registration = await navigator.serviceWorker.ready;

    let subscription = await registration.pushManager.getSubscription();

    if (!subscription) {
        subscription = await registration.pushManager.subscribe({
            userVisibleOnly: true,
            applicationServerKey: convertirClaveVapid(publicKey)
        });
    }

    const respuestaRegistro = await fetch('/api/push/subscribe', {
        method: 'POST',
        headers: getAuthHeaders({
            'Content-Type': 'application/json'
        }),
        body: JSON.stringify({
    subscription: subscription.toJSON(),
    revokeToken:
    localStorage.getItem('pushRevokeEndpoint') === subscription.endpoint
        ? localStorage.getItem('pushRevokeToken')
        : null
})
    });

    if (!respuestaRegistro.ok) {
        throw new Error(
            `Error registrando dispositivo: HTTP ${respuestaRegistro.status}`
        );
    }
    const datosRegistro = await respuestaRegistro.json();

if (datosRegistro.revokeToken) {
    localStorage.setItem('pushRevokeToken', datosRegistro.revokeToken);
    localStorage.setItem('pushRevokeEndpoint', subscription.endpoint);
}
localStorage.setItem('pushOwnerAccount', JSON.stringify({
    username: localStorage.getItem('username') || '',
    clubCode: localStorage.getItem('clubCode') || ''
}));
    status.textContent = 'Notificaciones activadas correctamente.';
} else if (permiso === 'denied') {
                    status.textContent =
                        'Has bloqueado las notificaciones. Puedes cambiarlo en los ajustes del navegador.';
                } else {
                    status.textContent =
                        'No has concedido permiso para recibir notificaciones.';
                }

                await comprobarEstadoNotificaciones();

            } catch (error) {
                console.error('Error solicitando permiso:', error);
                status.textContent =
                    'No se pudo solicitar el permiso de notificaciones.';
                botonActivar.disabled = false;
            }
        });
    }
        // Convertir la clave pública VAPID al formato que necesita el navegador
    function convertirClaveVapid(base64String) {
        const padding = '='.repeat((4 - base64String.length % 4) % 4);
        const base64 = (base64String + padding)
            .replace(/-/g, '+')
            .replace(/_/g, '/');

        const rawData = window.atob(base64);

        return Uint8Array.from(rawData, caracter => caracter.charCodeAt(0));
    }
    // Desactivar las notificaciones de este dispositivo
    const botonDesactivar = document.getElementById('disable-notifications');

    if (botonDesactivar) {
        botonDesactivar.addEventListener('click', async () => {
            const status = document.getElementById('notification-status');

            botonDesactivar.disabled = true;

            try {
                const registration = await navigator.serviceWorker.ready;
                const subscription = await registration.pushManager.getSubscription();

                if (subscription) {
                    const respuesta = await fetch('/api/push/subscribe', {
                        method: 'DELETE',
                        headers: getAuthHeaders({
                            'Content-Type': 'application/json'
                        }),
                        body: JSON.stringify({
                            endpoint: subscription.endpoint
                        })
                    });

                    if (!respuesta.ok) {
                        throw new Error(`Error del servidor: HTTP ${respuesta.status}`);
                    }

                    const eliminada = await subscription.unsubscribe();

                    if (!eliminada) {
                        throw new Error('El navegador no pudo cancelar la suscripción');
                    }
                }

                status.textContent = 'Notificaciones desactivadas correctamente.';
                await comprobarEstadoNotificaciones();

            } catch (error) {
                console.error('Error desactivando notificaciones:', error);
                status.textContent =
                    'No se pudieron desactivar las notificaciones.';
                botonDesactivar.disabled = false;
            }
        });
    }

    comprobarEstadoNotificaciones();

});
