let sortDirection = {}; // Para controlar la dirección de ordenación por columna
let allUsers = []; // Almacenar todos los usuarios cargados
let currentFilter = 'activos'; // Filtro actual
let currentSearch = ''; // Búsqueda actual por usuario
const pendingUserActions = new Set();

function getUserManagementContext() {
    const username = localStorage.getItem('username') || '';
    const role = (localStorage.getItem('role') || '').toLowerCase().trim().replace('í', 'i');
    const clubCode = localStorage.getItem('clubCode') || '';

    return {
        username,
        role,
        clubCode,
        isSuperadmin:
            username === 'superadmin' &&
            role === 'lider' &&
            clubCode === 'SUPERADMIN'
    };
}

function isProtectedUser(user) {
    const role = (user.role || '').toLowerCase().trim().replace('í', 'i');
    return (
        role === 'lider' ||
        (user.username || '').toLowerCase() === 'superadmin' ||
        (user.clubCode || '').trim().toUpperCase() === 'SUPERADMIN'
    );
}

function canManageListedUser(user) {
    const context = getUserManagementContext();
    const targetRole = (user.role || '').toLowerCase().trim().replace('í', 'i');

    if (
        !user.username ||
        user.username === context.username ||
        isProtectedUser(user) ||
        !['administrador', 'voluntario'].includes(targetRole)
    ) {
        return false;
    }

    if (context.isSuperadmin) return true;
    if (user.clubCode !== context.clubCode) return false;
    if (context.role === 'lider') return true;
    return context.role === 'administrador' && targetRole === 'voluntario';
}

function runUserActionOnce(key, buttonId, action) {
    if (pendingUserActions.has(key)) return Promise.resolve();

    pendingUserActions.add(key);
    const button = document.getElementById(buttonId);
    if (button) button.disabled = true;

    return Promise.resolve()
        .then(action)
        .catch(error => {
            notify(error.message || 'No se pudo completar la acción', 'error');
        })
        .finally(() => {
            pendingUserActions.delete(key);
            if (button && button.isConnected) button.disabled = false;
        });
}

function applyMobileUserTableLabels() {
    const table = document.getElementById('user-table');
    if (!table) return;

    const headers = Array.from(table.querySelectorAll('thead th')).map((th) => th.textContent.trim());
    if (headers.length === 0) return;

    const rows = Array.from(table.querySelectorAll('tbody tr'));
    rows.forEach((row) => {
        const cells = Array.from(row.children);

        if (cells.length === 1 && cells[0].colSpan > 1) {
            row.classList.add('mobile-full-row');
            cells[0].setAttribute('data-label', '');
            return;
        }

        row.classList.remove('mobile-full-row');
        cells.forEach((cell, index) => {
            cell.setAttribute('data-label', headers[index] || 'Dato');
        });
    });
}

function getAuthHeaders(extraHeaders = {}) {
    if (window.AuthUtils && typeof window.AuthUtils.getAuthHeaders === 'function') {
        return window.AuthUtils.getAuthHeaders({ extraHeaders });
    }

    return { ...extraHeaders };
}

function notify(message, type = 'info') {
    if (window.AuthUtils && typeof window.AuthUtils.notify === 'function') {
        window.AuthUtils.notify(message, { type });
        return;
    }
    if (window.AuthUtils && typeof window.AuthUtils.showToast === 'function') {
        window.AuthUtils.showToast(message, { type });
        return;
    }
    alert(message);
}

function confirmAction(message, options = {}) {
    if (window.AuthUtils && typeof window.AuthUtils.confirmDialog === 'function') {
        return window.AuthUtils.confirmDialog(message, options);
    }

    return Promise.resolve(window.confirm(message));
}

function sortTable(columnIndex) {
    const table = document.getElementById('user-table');
    const rows = Array.from(table.rows).slice(1); // Excluir encabezado
    const isNumeric = !isNaN(rows[0].cells[columnIndex].innerText);

    sortDirection[columnIndex] = !sortDirection[columnIndex];

    rows.sort((a, b) => {
        const cellA = a.cells[columnIndex].innerText.toLowerCase();
        const cellB = b.cells[columnIndex].innerText.toLowerCase();

        if (isNumeric) {
            return sortDirection[columnIndex] ? parseFloat(cellA) - parseFloat(cellB) : parseFloat(cellB) - parseFloat(cellA);
        }
        return sortDirection[columnIndex] ? cellA.localeCompare(cellB) : cellB.localeCompare(cellA);
    });

    rows.forEach(row => table.tBodies[0].appendChild(row));
    applyMobileUserTableLabels();
}

async function loadUsers() {
    const tableBody = document.getElementById('user-table-body');
    tableBody.innerHTML = '';

    const {
        clubCode: currentClub,
        role: currentRole,
        isSuperadmin
    } = getUserManagementContext();
    
    console.log('👤 Cargando usuarios - Rol:', currentRole, 'Club:', currentClub);

    try {
        const res = await fetch('/api/users', {
            headers: getAuthHeaders()
        });
        if (!res.ok) throw new Error('Error al cargar usuarios');
        let users = await res.json();

        console.log('📊 Usuarios recibidos de Supabase:', users.length);

        // El superadministrador ve todos los clubes; los demás, solo el propio.
        users = users.filter(u => {
            const userClub = u.clubCode || '';
            const userRole = (u.role || '').toLowerCase().trim();
            const isNotLeader = userRole !== 'lider' && userRole !== 'líder';
            return (isSuperadmin || userClub === currentClub) && isNotLeader;
        });

        console.log('✅ Usuarios filtrados:', users.length);

        // Guardar todos los usuarios para filtrado
        allUsers = users;

        if (users.length === 0) {
            tableBody.innerHTML = '<tr><td colspan="10" style="text-align: center; color: #666;">No hay usuarios registrados</td></tr>';
            applyMobileUserTableLabels();
            return;
        }

        // Aplicar filtros actuales
        applyCurrentFilters();
    } catch (err) {
        console.error('❌ Error cargando usuarios:', err);
        tableBody.innerHTML = '<tr><td colspan="10" style="text-align: center; color: red;">Error al cargar usuarios</td></tr>';
        applyMobileUserTableLabels();
    }
}

function filterUsersByAccess(users, filter) {
    switch(filter) {
        case 'activos':
            return users.filter(u => u.active === true && !u.leftAt);
        case 'exmiembros':
            return users.filter(u => u.leftAt);
        case 'denegados':
            return users.filter(u => u.active === false && !u.leftAt);
        case 'todos':
        default:
            return users;
    }
}

function filterUsers(filter) {
    currentFilter = filter;

    const filterSelect = document.getElementById('user-filter');
    if (filterSelect && filterSelect.value !== filter) {
        filterSelect.value = filter;
    }
    
    applyCurrentFilters();
}

function searchUsers(searchValue) {
    currentSearch = (searchValue || '').trim().toLowerCase();
    applyCurrentFilters();
}

function filterUsersByFullName(users, searchValue) {
    if (!searchValue) return users;

    return users.filter((user) => {
        const fullName = (user.fullName || '').toLowerCase();
        return fullName.includes(searchValue);
    });
}

function applyCurrentFilters() {
    let filteredUsers = filterUsersByAccess(allUsers, currentFilter);
    filteredUsers = filterUsersByFullName(filteredUsers, currentSearch);
    renderUsers(filteredUsers);
}

function renderUsers(users) {
    const tableBody = document.getElementById('user-table-body');
    tableBody.innerHTML = '';
   
    if (users.length === 0) {
        tableBody.innerHTML = '<tr><td colspan="10" style="text-align: center; color: #666;">No hay usuarios con este filtro</td></tr>';
        return;
    }
    
    users.forEach(user => {
            const encoded = encodeURIComponent(user.username);
            const isActive = user.active === true;
            const accessButtonText = isActive ? 'Denegar Acceso' : 'Permitir Acceso';
            const accessButtonClass = isActive ? 'deny-access-btn' : 'allow-access-btn';
            const isFormerMember = !!user.leftAt;
            const context = getUserManagementContext();
            const canManage = canManageListedUser(user);
            const canEdit = !isProtectedUser(user) &&
                (user.username === context.username || canManage);
            const membershipBtn = canManage
              ? isFormerMember
                ? `<button id="membership-btn-${encoded}" onclick="readmitUser('${encoded}')" style="background:#388e3c;color:white;border:none;padding:8px 16px;border-radius:4px;cursor:pointer;margin-right:5px;">↩ Readmitir</button>`
                : `<button id="membership-btn-${encoded}" onclick="leaveUser('${encoded}')" style="background:#f57c00;color:white;border:none;padding:8px 16px;border-radius:4px;cursor:pointer;margin-right:5px;">🚪 Dar de baja</button>`
              : '';
            const deleteBtn = isFormerMember && canManage
              ? `<button id="delete-btn-${encoded}" onclick="deleteUserPermanently('${encoded}')" style="background:#c62828;color:white;border:none;padding:8px 16px;border-radius:4px;cursor:pointer;margin-right:5px;">🗑️ Eliminar</button>`
              : '';
            const editBtn = canEdit
              ? `<button onclick="editUser('${encoded}')" style="background: #0288d1; color: white; border: none; padding: 8px 16px; border-radius: 4px; cursor: pointer; margin-right: 5px;">✏️ Editar</button>`
              : '';
            const agreementBtn =
              context.role === 'lider' &&
              !context.isSuperadmin &&
              user.role === 'voluntario' &&
              user.clubCode === context.clubCode
                ? `<button onclick="descargarAcuerdo('${encoded}')" style="background:#5e35b1;color:white;border:none;padding:8px 16px;border-radius:4px;cursor:pointer;margin-right:5px;">📄 Descargar acuerdo</button>`
                : '';
            const accessBtn = canManage && !isFormerMember
              ? `<button onclick="toggleUserAccess('${encoded}')" class="${accessButtonClass}" id="access-btn-${encoded}">${accessButtonText}</button>`
              : '';
            const row = document.createElement('tr');
            row.id = `user-row-${encoded}`;
            row.innerHTML = `
                <td><strong>${user.username || ''}</strong></td>
                <td>${user.fullName || ''}</td>
                <td>${user.email || ''}</td>
                <td>${user.dni || ''}</td>
                <td>${user.phone || ''}</td>
                <td>${user.address || ''}</td>
                <td>${user.km || ''}</td>
                <td>${user.clubCode || ''}</td>
                <td>${user.role || ''}</td>
                <td>
                    ${editBtn}
                    ${agreementBtn}
                    ${membershipBtn}
                    ${deleteBtn}
                    ${accessBtn}
                </td>
            `;
            tableBody.appendChild(row);
        });

    applyMobileUserTableLabels();
}

async function editUser(encodedKey) {
    const username = decodeURIComponent(encodedKey);
    
    try {
        // Obtener los datos actuales del usuario
        const res = await fetch('/api/users', {
            headers: getAuthHeaders()
        });
        if (!res.ok) throw new Error('Error al cargar usuario');
        const users = await res.json();
        
        const user = users.find(u => u.username === username);
        if (!user) {
            notify('Usuario no encontrado', 'error');
            return;
        }
        
        // Mostrar el modal con los datos actuales
        const context = getUserManagementContext();

const canChangeUsername =
    context.role === 'lider' &&
    !context.isSuperadmin &&
    user.clubCode === context.clubCode &&
    canManageListedUser(user);

const usernameInput = document.getElementById('editUsername');

usernameInput.value = user.username;
usernameInput.readOnly = !canChangeUsername;

document.getElementById('editUsernameHelp').textContent =
    canChangeUsername
        ? 'Puedes cambiar el nombre de usuario. El anterior quedará reservado.'
        : 'No tienes permisos para modificar el nombre de usuario.';
        document.getElementById('editPassword').value = '';
        document.getElementById('originalUsername').value = user.username;
        document.getElementById('editModal').style.display = 'block';
        
    } catch (err) {
        console.error('Error cargando usuario:', err);
        notify('Error al cargar los datos del usuario', 'error');
    }
}

function closeEditModal() {
    document.getElementById('editModal').style.display = 'none';
}

async function saveUserChanges(event) {
    event.preventDefault();
    const submitButton = event.submitter ||
        event.currentTarget.querySelector('button[type="submit"]');
    if (submitButton?.disabled) return;
    if (submitButton) submitButton.disabled = true;

    const originalUsername = document.getElementById('originalUsername').value;
const newUsername = document.getElementById('editUsername').value.trim();
const newPassword = document.getElementById('editPassword').value;

const usernameChanged = newUsername !== originalUsername;

    if (!originalUsername) {
        notify('No se ha identificado el usuario', 'error');
        if (submitButton) submitButton.disabled = false;
        return;
    }

    if (newPassword) {
        if (
            newPassword.length < 8 ||
            newPassword.trim().length === 0
        ) {
            notify('La contraseña debe tener al menos 8 caracteres y no estar vacía', 'error');
            if (submitButton) submitButton.disabled = false;
            return;
        }

        if (new TextEncoder().encode(newPassword).length > 72) {
            notify('La contraseña supera el tamaño máximo permitido', 'error');
            if (submitButton) submitButton.disabled = false;
            return;
        }
    }

    try {
        if (!usernameChanged && !newPassword) {
    closeEditModal();
    return;
}

if (usernameChanged && newPassword) {
    notify(
        'Debes cambiar el nombre de usuario y la contraseña por separado',
        'error'
    );
    return;
}

const payload = {};

if (usernameChanged) {

    if (document.getElementById('editUsername').readOnly) {
        notify('No tienes permisos para cambiar el nombre de usuario', 'error');
        return;
    }

    if (!/^[A-Za-z0-9_-]{1,100}$/.test(newUsername)) {
        notify('El nombre de usuario no es válido', 'error');
        return;
    }

    if (!window.confirm(
        '¿Quieres cambiar el nombre de usuario? ' +
        'El usuario deberá iniciar sesión con su nuevo nombre. ' +
        'El nombre anterior no podrá reutilizarse.'
    )) {
        return;
    }

    payload.username = newUsername;
}

if (newPassword) {
    payload.password = newPassword;
}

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

        if (!res.ok) {
            const error = await res.json().catch(() => ({}));
            throw new Error(
                error.error ||
                error.message ||
                'Error al actualizar usuario'
            );
        }

        notify('Usuario actualizado correctamente', 'success');
        closeEditModal();
        await loadUsers();

    } catch (err) {
        notify('Error al actualizar usuario: ' + err.message, 'error');
    } finally {
        if (submitButton) submitButton.disabled = false;
    }
}

async function toggleUserAccess(encodedKey) {
    const username = decodeURIComponent(encodedKey);

    return runUserActionOnce(`access:${username}`, `access-btn-${encodedKey}`, async () => {
        try {
            const response = await fetch(
                `/api/users/${encodeURIComponent(username)}/toggle-access`,
                {
                    method: 'PATCH',
                    headers: getAuthHeaders()
                }
            );

            if (response.ok) {
                const data = await response.json();

                const button = document.getElementById(`access-btn-${encodedKey}`);
                if (button) {
                    if (data.active) {
                        button.textContent = 'Denegar Acceso';
                        button.className = 'deny-access-btn';
                    } else {
                        button.textContent = 'Permitir Acceso';
                        button.className = 'allow-access-btn';
                    }
                }

                notify(data.message || 'Estado actualizado correctamente', 'success');
            } else {
                const error = await response.json().catch(() => ({}));
                notify(error.message || 'Error al cambiar el estado de acceso del usuario', 'error');
            }
        } catch (error) {
            console.error('Error cambiando estado de acceso:', error);
            notify('Error al cambiar el estado de acceso del usuario', 'error');
        }
    });
}

function redirectToPersonalizedInterface() {
    const params = new URLSearchParams(window.location.search);
    const username = params.get('nombre');

    if (username) {
        // Redirigir directamente con el parámetro que ya tenemos
        window.location.href = `interfaz_personalizada.html?nombre=${encodeURIComponent(username)}`;
    } else {
        notify('Error: Usuario no identificado.', 'error');
        window.location.href = 'inicio_app1.html';
    }
}
    async function descargarAcuerdo(encodedKey) {
        const version = '2026-12-22-v1';
        const username = decodeURIComponent(encodedKey);
        try {
            const response = await fetch(
                `/api/users/${encodeURIComponent(username)}/acuerdo?version=${encodeURIComponent(version)}`,
                { headers: getAuthHeaders(), cache: 'no-store' }
            );
            const data = await response.json().catch(() => ({}));

            if (!response.ok) {
                throw new Error(
                    data.message ||
                    'No se pudo preparar el acuerdo'
                );
            }

            if (data.acuerdoVersion !== version) {
                throw new Error('El modelo de acuerdo ha cambiado. Actualiza la página (Ctrl+F5).');
            }

            if (Array.isArray(data.missing) && data.missing.length > 0) {
                notify(
                    `Faltan datos necesarios:\n- ${data.missing.join('\n- ')}`,
                    'error'
                );
                return;
            }

            const { jsPDF } = window.jspdf;
            const doc = new jsPDF({
                orientation: 'portrait',
                unit: 'mm',
                format: 'a4'
            });

            const margin = 15;
            const pageWidth = 210;
            const pageHeight = 297;
            const usableWidth = pageWidth - margin * 2;
            const contentBottom = 278;
            const fontSize = 11;
            const lineHeight = 5.2;
            let pageNumber = 1;
            let y;

            doc.setProperties({
                title: 'Acuerdo de compromiso de voluntariado',
                subject: 'Modelo de acuerdo de voluntariado - ' + version,
                author: data.club.legalName
            });

            const drawPageHeader = () => {
                doc.setTextColor(100, 100, 100);
                doc.setFontSize(8);
                doc.text('Modelo ' + version, pageWidth / 2, 12, { align: 'center' });
                doc.setTextColor(20, 20, 20);
                doc.setFont('helvetica', 'bold');
                doc.setFontSize(fontSize);
                doc.text(
                    'ACUERDO DE COMPROMISO DE VOLUNTARIADO',
                    pageWidth / 2,
                    23,
                    { align: 'center' }
                );
                doc.setFont('helvetica', 'normal');
                y = 32;
            };

            const addPage = () => {
                doc.addPage();
                pageNumber += 1;
                drawPageHeader();
            };

            const ensureSpace = height => {
                if (y + height > contentBottom) addPage();
            };

            drawPageHeader();

            const addParagraph = (text, options = {}) => {
                const paragraphFontSize = options.fontSize || fontSize;
                const fontStyle = options.bold ? 'bold' : 'normal';
                const indent = options.indent || 0;
                const textColor = options.color || [20, 20, 20];
                doc.setFont('helvetica', fontStyle);
                doc.setFontSize(paragraphFontSize);
                const lines = doc.splitTextToSize(text, usableWidth - indent);
                lines.forEach(line => {
                    ensureSpace(lineHeight);
                    doc.setFont('helvetica', fontStyle);
                    doc.setFontSize(paragraphFontSize);
                    doc.setTextColor(...textColor);
                    doc.text(line, margin + indent, y);
                    y += lineHeight;
                });
                y += options.after || 2;
            };

            const registryDate = data.club.registryDate
                ? new Date(`${data.club.registryDate}T00:00:00`).toLocaleDateString('es-ES')
                : '';
            const registrySection = String(data.club.registrySection || '')
                .trim()
                .replace(/^secci[oó]n(?:\s+|:\s*)/i, '');
            const volunteerAddress =
                `${data.user.address}${data.user.city ? `, ${data.user.city}` : ''}${data.user.postalCode ? `, CP ${data.user.postalCode}` : ''}`;

            addParagraph(
                `D. ${data.club.presidentName}, mayor de edad, con D.N.I. nº ${data.club.presidentDni}, en calidad de presidente de la entidad denominada «${data.club.legalName}», con sede social en ${data.club.registeredAddress}, inscrita en ${data.club.registryName} como entidad de voluntariado (Sección ${registrySection} con el número ${data.club.registryNumber}, ${registryDate}).`
            );
            addParagraph(
                `D. ${data.user.fullName}, con DNI ${data.user.dni} y con domicilio en ${volunteerAddress}.`
            );
            addParagraph(
                'CONSENTIMIENTO TUTOR (sólo para menores de edad). D/Dña. ____________________________________ mayor de edad, con DNI __________________, y con domicilio en ____________________________________, de ____________________, provincia de ____________________, como Tutor/a de __________________________________, le autorizo a formar parte del voluntariado de ' +
                data.club.legalName +
                ', en las condiciones que marca el siguiente compromiso.'
            );
            addParagraph('Firma Tutor: ____________________________________', { after: 3 });

            addParagraph('Primera. Compromisos del voluntario/a.', { bold: true, after: 1 });
            addParagraph(
                'Como voluntario/a se incorpora a este programa y se compromete a:',
                { after: 1 }
            );

            const voluntaryClauses = [
                `a) Desarrollar la labor que le sea encomendada como voluntario/a sin una dedicación periódica fija, pero con una cantidad anual mínima establecida en sus estatutos.`,
                `b) Cumplir los compromisos adquiridos con ${data.club.legalName}, respetando sus fines y normativas.`,
                `c) Guardar confidencialidad de la información recibida y conocida en el desarrollo de la actividad.`,
                `d) Actuar de forma altruista diligente y solidaria, rechazando cualquier contraprestación material de personas que resulten beneficiadas o de otras relacionadas con su acción.`,
                `e) Respetar los derechos de los beneficiarios de su actividad voluntaria.`,
                `f) Participar en las tareas formativas previstas por la organización para el desarrollo de las funciones y actividades confiadas, así como las que con carácter permanente se precisen para mantener la calidad de los servicios que se presten.`,
                `g) Respetar y cuidar los recursos materiales que pongan a su disposición la organización.`,
                `i) No utilizar los medios, recursos, y el nombre de ${data.club.legalName} para fines particulares, ni representar al mismo salvo que expresamente sea autorizado para ello.`
            ];
            voluntaryClauses.forEach(clause => addParagraph(clause, { indent: 3, after: 0.8 }));

            addParagraph('Segundo. Compromiso de la entidad.', { bold: true, after: 1 });
            addParagraph('La entidad se compromete a:', { after: 1 });
            const clubClauses = [
                'a) Proporcionar al voluntario/a la información, formación, orientación, apoyo y medios materiales necesarios para el desempeño de las funciones asignadas, con carácter previo y permanente.',
                'b) Asegurar al voluntario/a contra riesgos de accidente y responsabilidad civil derivados del ejercicio de su actividad voluntaria, de acuerdo con las disposiciones legales o reglamentarias de aplicación.',
                'c) Compensar o facilitar los gastos, autorizados por la entidad, para el desarrollo de su actividad voluntaria en la misma, en particular el transporte y el avituallamiento considerados para la misma.',
                'd) Facilitar al voluntario/a una acreditación identificativa de su condición de voluntario/a.',
                'e) Expedir, tras solicitud expresa de los voluntarios, un certificado de los servicios prestados, así como la fecha, duración y naturaleza de los mismos.',
                'f) Llevar un registro de altas y bajas del personal voluntario.'
            ];
            clubClauses.forEach(clause => addParagraph(clause, { indent: 3, after: 0.8 }));

            addPage();

            addParagraph('Tercero. Condiciones para el desarrollo de la tarea.', { bold: true, after: 1 });
            addParagraph(
                'Se manifiesta expresamente que la labor del voluntario/a será desarrollada de manera desinteresada y con carácter solidario, voluntaria, gratuita y libremente, sin existir causa de relación laboral, funcionarial o mercantil, o de una obligación personal o deber jurídico, sin retribución económica, y tras recibir la formación, si fuera obligatoria (general y/o específica), para la realización de la misma.'
            );

            addParagraph('Cuarto. Duración y Causas de resolución del acuerdo/compromiso.', { bold: true, after: 1 });
            addParagraph(
                'El presente compromiso finalizará el 30 de junio de ________. El compromiso permanecerá hasta que se incurra en las causas estatutarias o reglamentarias para la pérdida de esta condición o cuando el voluntario/a decida rescindirlo, para lo cual deberá comunicar a la otra parte su decisión de forma escrita y expresa. Cualquiera de las partes puede dejar sin efecto este acuerdo notificándolo con una antelación de quince días.'
            );

            addParagraph('Quinto. Protección de datos personales.', { bold: true, after: 1 });
            addParagraph(
                'De conformidad con el Reglamento (UE) 2016/679 y la Ley Orgánica 3/2018, los datos personales del voluntario/a serán tratados por la entidad identificada en este acuerdo para gestionar la relación de voluntariado, sus gastos y las obligaciones legales correspondientes.'
            );
            addParagraph(
                'El voluntario/a podrá ejercer sus derechos de acceso, rectificación, supresión, oposición, limitación y portabilidad, cuando procedan, mediante escrito dirigido al domicilio social de la entidad, así como presentar una reclamación ante la Agencia Española de Protección de Datos.'
            );
            addParagraph(
                'La información adicional estará disponible en la política de privacidad o anexo informativo de la entidad.'
            );

            addParagraph('Y en prueba de conformidad, firma el presente documento en,', { after: 2 });
            addParagraph(
                `${data.club.signatureCity} a ____________________`,
                { after: 5 }
            );

            doc.setFont('helvetica', 'normal');
            doc.setFontSize(fontSize);
            const volunteerNameLines = doc.splitTextToSize(data.user.fullName, 63);
            const presidentNameLines = doc.splitTextToSize(data.club.presidentName, 60);
            ensureSpace(
                23 + Math.min(
                    Math.max(volunteerNameLines.length, presidentNameLines.length) * lineHeight,
                    contentBottom
                )
            );
            doc.text('El voluntario.', margin, y);
            doc.text('Por la Entidad:', 135, y);
            y += 18;
            doc.line(margin, y, 78, y);
            doc.line(135, y, 195, y);
            y += 5;
            const signatureNameLines = Math.max(
                volunteerNameLines.length,
                presidentNameLines.length
            );
            for (let line = 0; line < signatureNameLines; line++) {
                ensureSpace(lineHeight);
                if (volunteerNameLines[line]) {
                    doc.text(volunteerNameLines[line], margin, y);
                }
                if (presidentNameLines[line]) {
                    doc.text(presidentNameLines[line], 135, y);
                }
                y += lineHeight;
            }

            const pageCount = doc.getNumberOfPages();
            for (let currentPage = 1; currentPage <= pageCount; currentPage++) {
                doc.setPage(currentPage);
                doc.setFontSize(8);
                doc.setTextColor(100, 100, 100);
                doc.text(`${currentPage} / ${pageCount}`, 195, pageHeight - 5, { align: 'right' });
            }

            doc.save(`Acuerdo_voluntariado_${username}.pdf`);
            notify('Acuerdo generado correctamente.', 'success');
        } catch (error) {
            notify(error.message || 'No se pudo generar el acuerdo', 'error');
        }
    }

    window.descargarAcuerdo = descargarAcuerdo;


function exportToExcel() {
    try {
        const table = document.getElementById('user-table');
        const rows = Array.from(table.rows);

        const headers = Array.from(rows[0].cells).slice(0, -1).map(cell => cell.innerText);
        const datos = rows.slice(1).map(row => {
            const rowData = {};
            Array.from(row.cells).slice(0, -1).forEach((cell, index) => {
                rowData[headers[index]] = cell.innerText.trim();
            });
            return rowData;
        });

        if (datos.length === 0) {
            notify('No hay datos para exportar', 'info');
            return;
        }

        generarExcelHTMLUsuarios(datos, headers);
    } catch (error) {
        console.error('Error al exportar:', error);
        notify('Error al exportar usuarios', 'error');
    }
}

function generarExcelHTMLUsuarios(datos, headers) {
    try {
        const escaparHTML = valor => String(valor ?? '')
            .replace(/&/g, '&amp;')
            .replace(/</g, '&lt;')
            .replace(/>/g, '&gt;')
            .replace(/"/g, '&quot;')
            .replace(/'/g, '&#39;');
        const fechaTexto = new Date().toLocaleDateString('es-ES');
        const columnas = headers.length;
        const encabezados = headers.map(header => `<th>${escaparHTML(header)}</th>`).join('');
        const filas = datos.map((fila, indice) => {
            const clase = indice % 2 === 0 ? 'fila-clara' : 'fila-alterna';
            return `<tr class="${clase}">${headers.map(header => `<td>${escaparHTML(fila[header])}</td>`).join('')}</tr>`;
        }).join('');
        const total = `<tr class="fila-total"><td colspan="${columnas - 1}">TOTAL USUARIOS</td><td>${datos.length}</td></tr>`;
        const htmlExcel = `
<!DOCTYPE html>
<html lang="es">
<head>
  <meta charset="UTF-8" />
  <style>
    body { font-family: Calibri, Arial, sans-serif; color: #263238; }
    table { border-collapse: collapse; min-width: 1200px; }
    th, td { border: 1px solid #7f8c8d; padding: 8px 10px; white-space: nowrap; }
    .titulo { background: #004d40; color: #ffffff; font-size: 18pt; font-weight: 700; text-align: left; padding: 14px; }
    .subtitulo { background: #e0f2f1; color: #456a68; font-style: italic; text-align: left; padding: 8px 10px; }
    .cabeceras th { background: #00695c; color: #ffffff; font-weight: 700; text-align: center; }
    .fila-clara td { background: #ffffff; }
    .fila-alterna td { background: #f2f7f6; }
    .fila-total td { background: #d9ead3; font-weight: 700; text-align: right; }
    .fila-total td:last-child { background: #26a69a; color: #ffffff; font-size: 12pt; }
  </style>
</head>
<body>
  <table>
    <tr><th class="titulo" colspan="${columnas}">USUARIOS REGISTRADOS</th></tr>
    <tr><td class="subtitulo" colspan="${columnas}">Informe generado el ${fechaTexto} | Datos visibles en el listado: ${datos.length}</td></tr>
    <tr class="cabeceras">${encabezados}</tr>
    ${filas}
    ${total}
  </table>
</body>
</html>`;
        const blob = new Blob(['\uFEFF' + htmlExcel], {
            type: 'application/vnd.ms-excel;charset=utf-8;'
        });
        const nombreArchivo = `Usuarios_${new Date().toISOString().slice(0, 10)}.xls`;
        const url = URL.createObjectURL(blob);
        const enlace = document.createElement('a');
        enlace.href = url;
        enlace.download = nombreArchivo;
        enlace.style.visibility = 'hidden';
        document.body.appendChild(enlace);
        enlace.click();
        document.body.removeChild(enlace);
        URL.revokeObjectURL(url);
    } catch (error) {
        console.error('Error generando Excel con estilos:', error);
        generarCSVUsuarios(datos);
    }
}

function generarCSVUsuarios(datos) {
    const cabeceras = Object.keys(datos[0]);
    let csv = cabeceras.join(';') + '\n';
    
    datos.forEach(row => {
        const valores = cabeceras.map(cabecera => {
            let valor = row[cabecera] || '';
            valor = String(valor).replace(/"/g, '""');
            if (valor.includes(';') || valor.includes('\n') || valor.includes('"')) {
                valor = '"' + valor + '"';
            }
            return valor;
        });
        csv += valores.join(';') + '\n';
    });
    
    const bom = '\uFEFF';
    const blob = new Blob([bom + csv], { type: 'text/csv;charset=utf-8;' });
    const link = document.createElement('a');
    const url = URL.createObjectURL(blob);
    
    const hoy = new Date();
    const nombreArchivo = `Usuarios_${hoy.toISOString().slice(0,10)}.csv`;
    
    link.setAttribute('href', url);
    link.setAttribute('download', nombreArchivo);
    link.style.visibility = 'hidden';
    
    document.body.appendChild(link);
    link.click();
    document.body.removeChild(link);
}

async function deleteUserPermanently(encodedKey) {
    const username = decodeURIComponent(encodedKey);

    return runUserActionOnce(`delete:${username}`, `delete-btn-${encodedKey}`, async () => {
        const accepted = await confirmAction(
            `Se eliminará definitivamente a ${username} y todos sus formularios. Los justificantes se procesarán posteriormente mediante la cola segura. Esta acción no se puede deshacer.`,
            { title: 'Eliminar usuario', confirmText: 'Eliminar', cancelText: 'Cancelar', danger: true }
        );
        if (!accepted) return;
        try {
            const res = await fetch(
                `/api/users/${encodeURIComponent(username)}/permanent`,
                {
                    method: 'DELETE',
                    headers: getAuthHeaders()
                }
            );
            const result = await res.json().catch(() => ({}));
            if (!res.ok) throw new Error(result.message || 'No se pudo eliminar el usuario');
            notify(
                result.message || 'Usuario eliminado. Los justificantes se procesarán mediante la cola segura.',
                'success'
            );
            await loadUsers();
        } catch (err) {
            notify('Error: ' + err.message, 'error');
        }
    });
}

async function leaveUser(encodedKey) {
    const username = decodeURIComponent(encodedKey);

    return runUserActionOnce(`membership:${username}`, `membership-btn-${encodedKey}`, async () => {
        const accepted = await confirmAction(
            `¿Dar de baja a ${username} del club? Sus datos se conservarán.`,
            { title: 'Dar de baja usuario', confirmText: 'Dar de baja', cancelText: 'Cancelar', danger: true }
        );
        if (!accepted) return;
        try {
            const res = await fetch(
                `/api/users/${encodeURIComponent(username)}/leave`,
                {
                    method: 'PATCH',
                    headers: getAuthHeaders()
                }
            );
            const result = await res.json().catch(() => ({}));
            if (!res.ok) throw new Error(result.message || 'No se pudo dar de baja al usuario');
            notify(result.message || 'Usuario dado de baja correctamente', 'success');
            await loadUsers();
        } catch (err) {
            notify('Error: ' + err.message, 'error');
        }
    });
}

async function readmitUser(encodedKey) {
    const username = decodeURIComponent(encodedKey);

    return runUserActionOnce(`membership:${username}`, `membership-btn-${encodedKey}`, async () => {
        const accepted = await confirmAction(
            `¿Readmitir a ${username} en el club?`,
            { title: 'Readmitir usuario', confirmText: 'Readmitir', cancelText: 'Cancelar' }
        );
        if (!accepted) return;
        try {
            const res = await fetch(
                `/api/users/${encodeURIComponent(username)}/readmit`,
                {
                    method: 'PATCH',
                    headers: getAuthHeaders()
                }
            );
            const result = await res.json().catch(() => ({}));
            if (!res.ok) throw new Error(result.message || 'No se pudo readmitir al usuario');
            notify(result.message || 'Usuario readmitido correctamente', 'success');
            await loadUsers();
        } catch (err) {
            notify('Error: ' + err.message, 'error');
        }
    });
}

// Cargar usuarios al iniciar
loadUsers();

// Cerrar modal al hacer clic fuera de él
window.onclick = function(event) {
    const modal = document.getElementById('editModal');
    if (event.target === modal) {
        closeEditModal();
    }
}

