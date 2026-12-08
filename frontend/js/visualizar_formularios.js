const params = new URLSearchParams(window.location.search);
        const username = params.get('nombre');
        const currentUserData = JSON.parse(localStorage.getItem(username));

        function getUserDisplayName(targetUsername) {
            const user = allUsers[targetUsername] || {};
            return user.fullName || user.fullname || user.full_name || targetUsername;
        }

        function getAuthHeaders(extraHeaders = {}) {
            if (window.AuthUtils && typeof window.AuthUtils.getAuthHeaders === 'function') {
                return window.AuthUtils.getAuthHeaders({ userHint: username, extraHeaders });
            }

            return { ...extraHeaders };
        }

        function handleAuthFailure(response) {
            if (window.AuthUtils && typeof window.AuthUtils.handleAuthFailure === 'function') {
                return window.AuthUtils.handleAuthFailure(response);
            }
            return false;
        }

async function abrirJustificanteSeguro(categoria, gastoId) {
    if (!gastoId) {
        alert('No se ha encontrado el identificador del justificante.');
        return;
    }

    const ventana = window.open('', '_blank');

    try {
        const endpoint =
            `/api/formularios/tickets/${categoria}/${encodeURIComponent(gastoId)}/acceso`;

        const { response, authHandled } =
            await window.AuthUtils.authFetch(endpoint);

        if (authHandled) {
            if (ventana) ventana.close();
            return;
        }

        if (!response.ok) {
            throw new Error('No se pudo obtener el justificante');
        }

        const data = await response.json();

        if (!data.url) {
            throw new Error('El servidor no devolvió el archivo');
        }

        if (ventana) {
            ventana.location.href = data.url;
        } else {
            alert('Permite las ventanas emergentes para abrir el justificante.');
        }
    } catch (error) {
        if (ventana) ventana.close();
        console.error('Error abriendo justificante:', error);
        alert('No se pudo abrir el justificante.');
    }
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

        if (!currentUserData || !currentUserData.clubCode) {
            notify('Error: Código del club no encontrado.', 'error');
            window.location.href = 'inicio_app1.html';
        }

        const currentClubCode = currentUserData.clubCode;
        let sortDirection = {}; // Track sort direction for each column
        let allFormularios = []; // Cache de todos los formularios
        let allUsers = {}; // Cache de usuarios
        let trackerLoadedOnce = false;
        let latestPendingReminder = null;
        let pendingReminderModalOpen = false;
        let currentEditingFormUpdatedAt = null;

        function applyMobileFormsTableLabels() {
            const table = document.getElementById('forms-table');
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

        const monthNames = [
            'enero', 'febrero', 'marzo', 'abril', 'mayo', 'junio',
            'julio', 'agosto', 'septiembre', 'octubre', 'noviembre', 'diciembre'
        ];

        function getDefaultTrackerPeriod() {
            const now = new Date();
            let year = now.getFullYear();
            let month = now.getMonth();

            if (now.getDate() <= 5) {
                month -= 1;
                if (month < 0) {
                    month = 11;
                    year -= 1;
                }
            }

            return { year, month };
        }

        function getTrackerPeriodFromFilters() {
            const yearValue = document.getElementById('filter-year').value;
            const monthValue = document.getElementById('filter-month').value;

            if (yearValue !== 'all' && monthValue !== 'all') {
                return {
                    year: parseInt(yearValue, 10),
                    month: parseInt(monthValue, 10)
                };
            }

            return getDefaultTrackerPeriod();
        }

        function renderUsersList(elementId, users, emptyText) {
            const list = document.getElementById(elementId);
            if (!list) return;

            list.innerHTML = '';

            if (!Array.isArray(users) || users.length === 0) {
                const item = document.createElement('li');
                item.textContent = emptyText;
                list.appendChild(item);
                return;
            }

            users.forEach((user) => {
                const item = document.createElement('li');
                item.textContent = user.fullName || user.username;
                list.appendChild(item);
            });
        }

        function renderPendingAlert(pendientes, completadosCount, totalVoluntarios, periodLabel) {
            const alertEl = document.getElementById('tracker-pending-alert');
            if (!alertEl) return;

            const pendingCount = Array.isArray(pendientes) ? pendientes.length : 0;
            const pendingNames = (Array.isArray(pendientes) ? pendientes : [])
                .map((user) => user.fullName || user.username)
                .filter(Boolean);

            if (pendingCount === 0) {
                latestPendingReminder = null;
                closePendingReminderModal();
                alertEl.classList.add('visible');
                alertEl.innerHTML = `
                    <strong>Todo al día.</strong> ${periodLabel} no tiene formularios pendientes de entrega.
                `;
                alertEl.style.borderColor = '#a5d6a7';
                alertEl.style.background = 'linear-gradient(135deg, #f1f8e9, #e8f5e9)';
                alertEl.style.color = '#1b5e20';
                return;
            }

            const visibleNames = pendingNames.slice(0, 4).join(', ');
            const remaining = pendingCount - Math.min(pendingNames.length, 4);
            const namesSuffix = remaining > 0 ? ` y ${remaining} más` : '';
            const reminderLines = pendingNames.map((name) => `- ${name}`).join('\n');

            latestPendingReminder = {
                periodLabel,
                pendingCount,
                completadosCount,
                totalVoluntarios,
                pendingNames,
                reminderText: [
                    `Asunto: Recordatorio de formulario pendiente`,
                    ``,
                    `Hola,`,
                    ``,
                    `Te recuerdo que tienes pendiente la entrega del formulario correspondiente a ${periodLabel}.`,
                    ``,
                    `Pendientes (${pendingCount}):`,
                    reminderLines || '- Sin nombres disponibles',
                    ``,
                    `Gracias.`
                ].join('\n')
            };

            alertEl.classList.add('visible');
            alertEl.style.borderColor = '#ffcc80';
            alertEl.style.background = 'linear-gradient(135deg, #fff8e1, #fffde7)';
            alertEl.style.color = '#7a4b00';
            alertEl.innerHTML = `
                <strong>Atención:</strong> faltan ${pendingCount} formularios por entregar en ${periodLabel}.
                ${visibleNames ? `Pendientes: ${visibleNames}${namesSuffix}.` : ''}
                <div class="tracker-alert-actions">
                    <button type="button" class="tracker-copy-button" onclick="openPendingReminderModal()">📝 Ver recordatorio</button>
                </div>
            `;
        }

        function buildPendingReminderText() {
            return latestPendingReminder?.reminderText || '';
        }

        function renderPendingReminderModalContent() {
            if (!latestPendingReminder) return;

            const periodEl = document.getElementById('reminder-modal-period');
            const listEl = document.getElementById('reminder-modal-list');
            const textEl = document.getElementById('reminder-modal-text');

            if (periodEl) {
                periodEl.textContent = `${latestPendingReminder.periodLabel} · ${latestPendingReminder.pendingCount} pendientes de ${latestPendingReminder.totalVoluntarios} voluntarios`;
            }

            if (listEl) {
                const names = Array.isArray(latestPendingReminder.pendingNames) ? latestPendingReminder.pendingNames : [];
                listEl.innerHTML = names.length > 0
                    ? names.map((name) => `<li>${name}</li>`).join('')
                    : '<li>Sin nombres disponibles.</li>';
            }

            if (textEl) {
                textEl.value = buildPendingReminderText();
            }
        }

        function openPendingReminderModal() {
            if (!latestPendingReminder) {
                if (window.AuthUtils && typeof window.AuthUtils.showToast === 'function') {
                    window.AuthUtils.showToast('No hay recordatorio disponible.', { type: 'info' });
                }
                return;
            }

            renderPendingReminderModalContent();

            const overlay = document.getElementById('reminder-modal-overlay');
            if (!overlay) return;

            overlay.classList.add('visible');
            overlay.setAttribute('aria-hidden', 'false');
            pendingReminderModalOpen = true;

            const textEl = document.getElementById('reminder-modal-text');
            if (textEl) {
                textEl.focus();
                textEl.select();
            }
        }

        function closePendingReminderModal() {
            const overlay = document.getElementById('reminder-modal-overlay');
            if (!overlay) return;

            overlay.classList.remove('visible');
            overlay.setAttribute('aria-hidden', 'true');
            pendingReminderModalOpen = false;
        }

        async function copyReminderFromModal() {
            const textEl = document.getElementById('reminder-modal-text');
            const text = textEl ? textEl.value : buildPendingReminderText();

            if (!text) {
                if (window.AuthUtils && typeof window.AuthUtils.showToast === 'function') {
                    window.AuthUtils.showToast('No hay texto para copiar.', { type: 'info' });
                }
                return;
            }

            try {
                await navigator.clipboard.writeText(text);

                if (window.AuthUtils && typeof window.AuthUtils.showToast === 'function') {
                    window.AuthUtils.showToast('Recordatorio copiado al portapapeles.', { type: 'ok' });
                }
            } catch (error) {
                console.error('Error copiando recordatorio:', error);
                if (window.AuthUtils && typeof window.AuthUtils.showToast === 'function') {
                    window.AuthUtils.showToast('No se pudo copiar el recordatorio.', { type: 'error' });
                }
            }
        }

        window.openPendingReminderModal = openPendingReminderModal;
        window.closePendingReminderModal = closePendingReminderModal;
        window.copyReminderFromModal = copyReminderFromModal;

        async function copyPendingReminder() {
            if (!latestPendingReminder || !latestPendingReminder.reminderText) {
                if (window.AuthUtils && typeof window.AuthUtils.showToast === 'function') {
                    window.AuthUtils.showToast('No hay recordatorio pendiente para copiar.', { type: 'info' });
                } else {
                    notify('No hay recordatorio pendiente para copiar.', 'info');
                }
                return;
            }

            try {
                await navigator.clipboard.writeText(latestPendingReminder.reminderText);

                if (window.AuthUtils && typeof window.AuthUtils.showToast === 'function') {
                    window.AuthUtils.showToast('Recordatorio copiado al portapapeles.', { type: 'ok' });
                } else {
                    notify('Recordatorio copiado al portapapeles.', 'success');
                }
            } catch (error) {
                console.error('Error copiando recordatorio:', error);
                if (window.AuthUtils && typeof window.AuthUtils.showToast === 'function') {
                    window.AuthUtils.showToast('No se pudo copiar el recordatorio.', { type: 'error' });
                } else {
                    notify('No se pudo copiar el recordatorio.', 'error');
                }
            }
        }

        window.copyPendingReminder = copyPendingReminder;

        async function loadCompletionTracker() {
            try {
                const period = getTrackerPeriodFromFilters();
                const response = await fetch(`/api/formularios/estado-mensual?year=${period.year}&month=${period.month}`, {
                    headers: getAuthHeaders()
                });

                if (!response.ok) {
                    if (handleAuthFailure(response)) return;
                    throw new Error(`Error HTTP ${response.status}`);
                }

                const tracker = await response.json();
                const monthLabel = monthNames[tracker.month] || monthNames[period.month];
                const totalVoluntarios = Number(tracker.totalVoluntariosActivos || 0);
                const completadosCount = Number(tracker.completadosCount || 0);
                const pendientesCount = Number(tracker.pendientesCount || 0);
                const completionRate = totalVoluntarios > 0 ? Math.round((completadosCount / totalVoluntarios) * 100) : 0;

                const periodEl = document.getElementById('tracker-period');
                const totalEl = document.getElementById('metric-total');
                const completedEl = document.getElementById('metric-completed');
                const pendingEl = document.getElementById('metric-pending');
                const rateEl = document.getElementById('metric-rate');
                const progressFillEl = document.getElementById('tracker-progress-fill');
                const progressTextEl = document.getElementById('tracker-progress-text');

                if (periodEl) periodEl.textContent = `Periodo: ${monthLabel} de ${tracker.year}`;
                if (totalEl) totalEl.textContent = String(totalVoluntarios);
                if (completedEl) completedEl.textContent = String(completadosCount);
                if (pendingEl) pendingEl.textContent = String(pendientesCount);
                if (rateEl) rateEl.textContent = `${completionRate}%`;
                if (progressFillEl) progressFillEl.style.width = `${completionRate}%`;
                if (progressTextEl) progressTextEl.textContent = `${completadosCount} de ${totalVoluntarios} formularios entregados`;

                renderPendingAlert(tracker.pendientes, completadosCount, totalVoluntarios, `${monthLabel} de ${tracker.year}`);
                renderUsersList('pending-users-list', tracker.pendientes, 'No hay usuarios pendientes.');
                renderUsersList('completed-users-list', tracker.completados, 'Aún no hay usuarios completados.');
            } catch (error) {
                console.error('Error cargando seguimiento mensual:', error);
            }
        }

        function isTrackerVisible() {
            const tracker = document.getElementById('completion-tracker');
            return !!(tracker && !tracker.classList.contains('tracker-hidden'));
        }

        async function toggleCompletionTracker() {
            const tracker = document.getElementById('completion-tracker');
            const button = document.getElementById('toggle-tracker-button');

            if (!tracker || !button) {
                return;
            }

            const willShow = tracker.classList.contains('tracker-hidden');

            if (willShow) {
                tracker.classList.remove('tracker-hidden');
                const textEl = button.querySelector('.tracker-btn-text');
                if (textEl) textEl.textContent = 'Seguimiento mensual';
                button.classList.add('expanded');

                if (!trackerLoadedOnce) {
                    trackerLoadedOnce = true;
                    await loadCompletionTracker();
                } else {
                    await loadCompletionTracker();
                }
            } else {
                tracker.classList.add('tracker-hidden');
                const textEl = button.querySelector('.tracker-btn-text');
                if (textEl) textEl.textContent = 'Seguimiento mensual';
                button.classList.remove('expanded');
            }
        }

        window.toggleCompletionTracker = toggleCompletionTracker;

        async function loadUsers() {
            try {
                const response = await fetch('/api/users', {
                    headers: getAuthHeaders()
                });

                if (!response.ok) {
                    if (handleAuthFailure(response)) return;
                    throw new Error(`Error HTTP ${response.status}`);
                }

                const rawUsers = await response.json();
                const users = Array.isArray(rawUsers) ? rawUsers : [];
                
                // Guardar usuarios en cache
                users.forEach(user => {
                    allUsers[user.username] = user;
                });
                
                // Poblar el select de usuarios del mismo club y con rol de voluntario
                const userSelect = document.getElementById('filter-username');
                const clubUsers = users.filter(u => u.clubCode === currentClubCode && u.role === 'voluntario');
                
                clubUsers.forEach(user => {
                    const option = document.createElement('option');
                    option.value = user.username;
                    option.textContent = user.fullname || user.fullName || user.username;
                    userSelect.appendChild(option);
                });
            } catch (error) {
                console.error('Error cargando usuarios:', error);
            }
        }

        function populateYearFilterFromAPI() {
            const yearSet = new Set();
            
            // Obtener años únicos de allFormularios
            allFormularios.forEach(formData => {
                if (formData.clubCode === currentClubCode) {
                    yearSet.add(formData.year.toString());
                }
            });

            const yearFilter = document.getElementById('filter-year');
            // Limpiar opciones existentes excepto "Todos"
            while (yearFilter.options.length > 1) {
                yearFilter.remove(1);
            }
            
            // Agregar años ordenados
            Array.from(yearSet).sort().forEach(year => {
                const option = document.createElement('option');
                option.value = year;
                option.textContent = year;
                yearFilter.appendChild(option);
            });
        }

        async function loadForms() {
                        const year = document.getElementById('filter-year').value;
            const month = document.getElementById('filter-month').value;
            const username = document.getElementById('filter-username').value;

            if (year === 'all' && month === 'all' && username === 'all') {
                allFormularios = [];
                document.getElementById('forms-table-body').innerHTML = '';
                notify('Selecciona al menos un filtro para buscar formularios.', 'error');
                return;
            }

            const params = new URLSearchParams();

            if (year !== 'all') params.set('year', year);
            if (month !== 'all') params.set('month', month);
            if (username !== 'all') params.set('username', username);
            const tableBody = document.getElementById('forms-table-body');
            tableBody.innerHTML = ''; // Clear existing rows

            try {
                const response = await fetch(`/api/formularios?${params.toString()}`, {
                    headers: getAuthHeaders()
                });

                if (!response.ok) {
                    if (handleAuthFailure(response)) return;
                    throw new Error(`Error HTTP ${response.status}`);
                }

                const rawFormularios = await response.json();
                allFormularios = Array.isArray(rawFormularios) ? rawFormularios : [];
                
                // Filtrar formularios del mismo club
                const clubForms = allFormularios.filter(formData => formData.clubCode === currentClubCode);
                
                let i = 0;
                for (const formData of clubForms) {
                    const formUser = formData.username;
                    const year = formData.year;
                    const month = formData.month;
                    
                    // Obtener datos del usuario desde la caché cargada previamente
                    const userData = allUsers[formUser];
                    const fullName = userData?.fullname || userData?.fullName || formUser;

                        // --- Desplazamientos detalles con botón desplegable ---
                        const matchDetailsId = `match-details-${i}`;
                        const hasMatches = formData.matches && formData.matches.length > 0;
                        const matchDetailsContent = hasMatches 
                            ? formData.matches.map(match => `Fecha: ${match.date}, Localidad: ${match.locality}, Equipo: ${match.place}, Km: ${match.km}`).join('<br>')
                            : '<em style="color: #999;">No hay datos</em>';
                        const matchDetailsHtml = `
                            <button type="button" class="table-action table-action-view" onclick="toggleDetails('${matchDetailsId}')">Ver</button>
                            <div id="${matchDetailsId}" style="display:none; text-align:left; font-size:0.85em; margin-top:4px;">
                                ${matchDetailsContent}
                            </div>
                        `;

                        // --- Transporte detalles con botón desplegable (mostrar archivo si existe) ---
                        const transportDetailsId = `transport-details-${i}`;
                        const hasTransport = formData.transportExpenses && formData.transportExpenses.length > 0;
                        const transportDetailsContent = hasTransport
                            ? formData.transportExpenses.map(expense => {
                                let fileUrl = expense.url || expense.fileUrl || (typeof expense.file === 'string' ? expense.file : (expense.file && expense.file.url)) || null;
                                let fileType = expense.type || (expense.file && typeof expense.file === 'object' ? expense.file.type : '');
                                let fileIcon = fileType?.includes('pdf') ? '📄' : '🖼️';
                                let fileLink = expense.justificanteCaducadoAt
    ? '<br><span style="color:#888;">Justificante eliminado por caducidad</span>'
    : '<br><span style="color:#888;">Sin justificante</span>';
                                if (fileUrl && expense.id) {
    fileLink = `<br><a href="#" onclick="abrirJustificanteSeguro('transporte', '${expense.id}'); return false;" style="color: #0288d1;">${fileIcon} Ver archivo</a>`;
}
                                return `Fecha: ${expense.date}, Concepto: ${expense.concept || ''}, Importe: ${expense.amount}€${fileLink}`;
                            }).join('<br>')
                            : '<em style="color: #999;">No hay datos</em>';
                        const transportDetailsHtml = `
                            <button type="button" class="table-action table-action-view" onclick="toggleDetails('${transportDetailsId}')">Ver</button>
                            <div id="${transportDetailsId}" style="display:none; text-align:left; font-size:0.85em; margin-top:4px;">
                                ${transportDetailsContent}
                            </div>
                        `;

                        // --- Dietas detalles con botón desplegable (mostrar archivo si existe) ---
                        const dietDetailsId = `diet-details-${i}`;
                        const hasDiets = formData.dietExpenses && formData.dietExpenses.length > 0;
                        const dietDetailsContent = hasDiets
                            ? formData.dietExpenses.map(expense => {
                                let fileUrl = expense.url || expense.fileUrl || (typeof expense.file === 'string' ? expense.file : (expense.file && expense.file.url)) || null;
                                let fileType = expense.type || (expense.file && typeof expense.file === 'object' ? expense.file.type : '');
                                let fileIcon = fileType?.includes('pdf') ? '📄' : '🖼️';
                                let fileLink = expense.justificanteCaducadoAt
    ? '<br><span style="color:#888;">Justificante eliminado por caducidad</span>'
    : '<br><span style="color:#888;">Sin justificante</span>';
                                if (fileUrl && expense.id) {
    fileLink = `<br><a href="#" onclick="abrirJustificanteSeguro('dietas', '${expense.id}'); return false;" style="color: #f57c00;">${fileIcon} Ver archivo</a>`;
}
                                return `Fecha: ${expense.date}, Concepto: ${expense.concept || ''}, Importe: ${expense.amount}€${fileLink}`;
                            }).join('<br>')
                            : '<em style="color: #999;">No hay datos</em>';
                        const dietDetailsHtml = `
                            <button type="button" class="table-action table-action-view" onclick="toggleDetails('${dietDetailsId}')">Ver</button>
                            <div id="${dietDetailsId}" style="display:none; text-align:left; font-size:0.85em; margin-top:4px;">
                                ${dietDetailsContent}
                            </div>
                        `;

                        const row = document.createElement('tr');
                        row.innerHTML = `
                            <td>${fullName}</td>
                            <td>${year}</td>
                            <td>${new Date(0, month).toLocaleString('es-ES', { month: 'long' })}</td>
                            <td>${formData.trainingAttendance || ''}</td>
                            <td>${formData.weeksInMonth || formData.semanas || 0}</td>
                            <td>
                                ${matchDetailsHtml}
                            </td>
                            <td>
                                ${transportDetailsHtml}
                            </td>
                            <td>
                                ${dietDetailsHtml}
                            </td>
                            <td>
                                <button class="table-action table-action-edit" onclick="editForm('${formUser}', ${year}, ${month})">Editar</button>
                                <button class="table-action table-action-delete" onclick="deleteForm('${formUser}', ${year}, ${month})">Borrar</button>
                            </td>
                        `;
                        tableBody.appendChild(row);
                        i++;
                }
            } catch (error) {
                console.error('Error cargando formularios:', error);
                notify('Error al cargar los formularios', 'error');
            }

            applyMobileFormsTableLabels();

            // Mantener las opciones de años disponibles
            if (isTrackerVisible()) {
                loadCompletionTracker();
            }
        }

        function applyFilters() {
            const filterYear = document.getElementById('filter-year').value;
            const filterMonth = document.getElementById('filter-month').value;
            const filterUsername = document.getElementById('filter-username').value;

            const tableBody = document.getElementById('forms-table-body');
            tableBody.innerHTML = ''; // Clear existing rows

            // Filtrar formularios del mismo club
            const clubForms = allFormularios.filter(formData => formData.clubCode === currentClubCode);

            let i = 0;
            for (const formData of clubForms) {
                const formUser = formData.username;
                const year = formData.year.toString();
                const month = formData.month.toString();
                
                const matchesFilters =
                    (filterYear === 'all' || filterYear === year) &&
                    (filterMonth === 'all' || filterMonth === month) &&
                    (filterUsername === 'all' || filterUsername === formUser);

                if (matchesFilters) {
                    const userData = allUsers[formUser];
                    const fullName = userData?.fullname || userData?.fullName || formUser;

                    const matchDetailsId = `match-details-filter-${i}`;
                    const hasMatches = formData.matches && formData.matches.length > 0;
                    const matchDetailsContent = hasMatches
                        ? formData.matches.map(match => `Fecha: ${match.date}, Localidad: ${match.locality}, Equipo: ${match.place}, Km: ${match.km}`).join('<br>')
                        : '<em style="color: #999;">No hay datos</em>';
                    const matchDetailsHtml = `
                        <button type="button" class="table-action table-action-view" onclick="toggleDetails('${matchDetailsId}')">Ver</button>
                        <div id="${matchDetailsId}" style="display:none; text-align:left; font-size:0.85em; margin-top:4px;">
                            ${matchDetailsContent}
                        </div>
                    `;
                    const transportDetailsId = `transport-details-filter-${i}`;
                    const hasTransport = formData.transportExpenses && formData.transportExpenses.length > 0;
                    const transportDetailsContent = hasTransport
                        ? formData.transportExpenses.map(expense => {
                            let fileUrl = expense.url || expense.fileUrl || (typeof expense.file === 'string' ? expense.file : (expense.file && expense.file.url)) || null;
                            let fileType = expense.type || (expense.file && typeof expense.file === 'object' ? expense.file.type : '');
                            let fileIcon = fileType?.includes('pdf') ? '📄' : '🖼️';
                            let fileLink = expense.justificanteCaducadoAt
    ? '<br><span style="color:#888;">Justificante eliminado por caducidad</span>'
    : '<br><span style="color:#888;">Sin justificante</span>';
                            if (fileUrl && expense.id) {
    fileLink = `<br><a href="#" onclick="abrirJustificanteSeguro('transporte', '${expense.id}'); return false;" style="color: #0288d1;">${fileIcon} Ver archivo</a>`;
}
                            return `Fecha: ${expense.date}, Concepto: ${expense.concept || ''}, Importe: ${expense.amount}€${fileLink}`;
                        }).join('<br>')
                        : '<em style="color: #999;">No hay datos</em>';
                    const transportDetailsHtml = `
                        <button type="button" class="table-action table-action-view" onclick="toggleDetails('${transportDetailsId}')">Ver</button>
                        <div id="${transportDetailsId}" style="display:none; text-align:left; font-size:0.85em; margin-top:4px;">
                            ${transportDetailsContent}
                        </div>
                    `;
                    const dietDetailsId = `diet-details-filter-${i}`;
                    const hasDiets = formData.dietExpenses && formData.dietExpenses.length > 0;
                    const dietDetailsContent = hasDiets
                        ? formData.dietExpenses.map(expense => {
                            let fileUrl = expense.url || expense.fileUrl || (typeof expense.file === 'string' ? expense.file : (expense.file && expense.file.url)) || null;
                            let fileType = expense.type || (expense.file && typeof expense.file === 'object' ? expense.file.type : '');
                            let fileIcon = fileType?.includes('pdf') ? '📄' : '🖼️';
                            let fileLink = expense.justificanteCaducadoAt
    ? '<br><span style="color:#888;">Justificante eliminado por caducidad</span>'
    : '<br><span style="color:#888;">Sin justificante</span>';
                            if (fileUrl && expense.id) {
    fileLink = `<br><a href="#" onclick="abrirJustificanteSeguro('dietas', '${expense.id}'); return false;" style="color: #f57c00;">${fileIcon} Ver archivo</a>`;
}
                            return `Fecha: ${expense.date}, Concepto: ${expense.concept}, Importe: ${expense.amount}€${fileLink}`;
                        }).join('<br>')
                        : '<em style="color: #999;">No hay datos</em>';
                    const dietDetailsHtml = `
                        <button type="button" class="table-action table-action-view" onclick="toggleDetails('${dietDetailsId}')">Ver</button>
                        <div id="${dietDetailsId}" style="display:none; text-align:left; font-size:0.85em; margin-top:4px;">
                            ${dietDetailsContent}
                        </div>
                    `;
                    const row = document.createElement('tr');
                    row.innerHTML = `
                        <td>${fullName}</td>
                        <td>${year}</td>
                        <td>${new Date(0, formData.month).toLocaleString('es-ES', { month: 'long' })}</td>
                        <td>${formData.trainingAttendance || ''}</td>
                        <td>${formData.weeksInMonth || formData.semanas || 0}</td>
                        <td>
                            ${matchDetailsHtml}
                        </td>
                        <td>
                            ${transportDetailsHtml}
                        </td>
                        <td>
                            ${dietDetailsHtml}
                        </td>
                        <td>
                            <button class="table-action table-action-edit" onclick="editForm('${formUser}', ${formData.year}, ${formData.month})">Editar</button>
                            <button class="table-action table-action-delete" onclick="deleteForm('${formUser}', ${formData.year}, ${formData.month})">Borrar</button>
                        </td>
                    `;
                    tableBody.appendChild(row);
                    i++;
                }
            }

            applyMobileFormsTableLabels();

            if (isTrackerVisible()) {
                loadCompletionTracker();
            }
        }

        function sortTable(columnIndex) {
            const table = document.getElementById('forms-table');
            const rows = Array.from(table.rows).slice(1); // Exclude header row
            const isNumeric = !isNaN(rows[0].cells[columnIndex].innerText);

            // Toggle sort direction for the column
            sortDirection[columnIndex] = !sortDirection[columnIndex];

            rows.sort((a, b) => {
                const cellA = a.cells[columnIndex].innerText.toLowerCase();
                const cellB = b.cells[columnIndex].innerText.toLowerCase();

                if (isNumeric) {
                    return sortDirection[columnIndex] ? parseFloat(cellA) - parseFloat(cellB) : parseFloat(cellB) - parseFloat(cellA);
                }
                return sortDirection[columnIndex] ? cellA.localeCompare(cellB) : cellB.localeCompare(cellA);
            });

            rows.forEach(row => table.tBodies[0].appendChild(row)); // Re-append sorted rows
            applyMobileFormsTableLabels();
        }

        function goBack() {
            window.location.href = `interfaz_personalizada.html?nombre=${encodeURIComponent(username)}`;
        }

        function populateUserFilter() {
            const userSet = new Set();

            for (let i = 0; i < localStorage.length; i++) {
                const key = localStorage.key(i);
                if (key.startsWith('formData_')) {
                    const [_, username] = key.split('_');
                    // Solo incluir usuarios con el mismo código de club
                    const userData = JSON.parse(localStorage.getItem(username));
                    if (userData && userData.clubCode === currentClubCode) {
                        userSet.add(username);
                    }
                }
            }

            const userFilter = document.getElementById('filter-username');
            userSet.forEach(username => {
                const option = document.createElement('option');
                option.value = username;
                option.textContent = username;
                userFilter.appendChild(option);
            });
        }

        function populateYearFilter() {
            const yearSet = new Set();

            for (let i = 0; i < localStorage.length; i++) {
                const key = localStorage.key(i);
                if (key.startsWith('formData_')) {
                    const [_, __, year] = key.split('_');
                    yearSet.add(year);
                }
            }

            const yearFilter = document.getElementById('filter-year');
            Array.from(yearSet).sort().forEach(year => {
                const option = document.createElement('option');
                option.value = year;
                option.textContent = year;
                yearFilter.appendChild(option);
            });
        }

        function correctionJsonText(value) {
            if (value === null || value === undefined) {
                return 'Sin datos disponibles';
            }
            return JSON.stringify(value, null, 2);
        }

        async function loadCorrectionHistory() {
            const list = document.getElementById('corrections-history-list');
            const state = document.getElementById('corrections-history-state')?.value || 'pendiente';
            if (!list) return;

            list.textContent = 'Cargando historial...';
            try {
                const query = state === 'all' ? '' : `?estado=${encodeURIComponent(state)}`;
                const response = await fetch(`/api/formularios/historial${query}`, {
                    headers: getAuthHeaders()
                });

                if (!response.ok) {
                    if (handleAuthFailure(response)) return;
                    throw new Error(`Error HTTP ${response.status}`);
                }

                const corrections = await response.json();
                if (!Array.isArray(corrections)) {
                    throw new Error('Respuesta no válida del historial');
                }

                list.replaceChildren();
                if (corrections.length === 0) {
                    list.textContent = 'No hay correcciones para el estado seleccionado.';
                    return;
                }

                corrections.forEach((correction) => {
                    const card = document.createElement('article');
                    card.className = 'correction-history-item';

                    const title = document.createElement('h4');
                    const month = Number(correction.month);
                    const period = Number.isInteger(month) && month >= 0 && month < 12
                        ? `${monthNames[month]} ${correction.year}`
                        : 'Periodo no disponible';
                    title.textContent = `${correction.full_name || correction.username} — ${period}`;

                    const meta = document.createElement('p');
                    meta.className = 'correction-history-meta';
                    const status = correction.estado === 'revisada' ? 'Revisada' : 'Pendiente';
                    const date = correction.fecha
                        ? new Date(correction.fecha).toLocaleString('es-ES')
                        : 'Fecha no disponible';
                    meta.textContent = `Fecha: ${date} · Estado: ${status} · Modificado por: ${correction.modificado_por || 'No disponible'}`;

                    const comparison = document.createElement('div');
                    comparison.className = 'correction-history-comparison';
                    for (const [label, value] of [
                        ['Datos anteriores', correction.datos_anteriores],
                        ['Datos nuevos', correction.datos_nuevos]
                    ]) {
                        const column = document.createElement('div');
                        const heading = document.createElement('strong');
                        heading.textContent = label;
                        const content = document.createElement('pre');
                        content.textContent = correctionJsonText(value);
                        column.append(heading, content);
                        comparison.appendChild(column);
                    }

                    card.append(title, meta, comparison);
                    if (correction.estado === 'pendiente') {
                        const reviewButton = document.createElement('button');
                        reviewButton.type = 'button';
                        reviewButton.className = 'button-filter';
                        reviewButton.textContent = 'Marcar como revisada';
                        reviewButton.addEventListener('click', () => markCorrectionReviewed(correction.id));
                        card.appendChild(reviewButton);
                    }
                    list.appendChild(card);
                });
            } catch (error) {
                console.error('Error cargando historial de correcciones:', error);
                list.textContent = 'No se pudo cargar el historial de correcciones.';
                notify('No se pudo cargar el historial de correcciones.', 'error');
            }
        }

        async function markCorrectionReviewed(id) {
            try {
                const response = await fetch(
                    `/api/formularios/historial/${encodeURIComponent(id)}/revisar`,
                    {
                        method: 'PATCH',
                        headers: getAuthHeaders()
                    }
                );
                if (!response.ok) {
                    if (handleAuthFailure(response)) return;
                    let errorData = {};
                    try {
                        errorData = await response.json();
                    } catch (_) {
                        errorData = {};
                    }
                    notify(errorData.message || 'No se pudo marcar la corrección como revisada.', 'error');
                    return;
                }

                notify('Corrección marcada como revisada.', 'success');
                await loadCorrectionHistory();
            } catch (error) {
                console.error('Error marcando corrección como revisada:', error);
                notify('No se pudo marcar la corrección como revisada.', 'error');
            }
        }

        function toggleCorrectionsHistory() {
            const section = document.getElementById('corrections-history');
            if (!section) return;
            section.hidden = !section.hidden;
            if (!section.hidden) {
                loadCorrectionHistory();
            }
        }

        window.loadCorrectionHistory = loadCorrectionHistory;
        window.toggleCorrectionsHistory = toggleCorrectionsHistory;

        async function editForm(formUser, year, month) {
            currentEditingFormUpdatedAt = null;
            try {
                const response = await fetch(`/api/formularios/${formUser}`, {
                    headers: getAuthHeaders()
                });

                if (!response.ok) {
                    if (handleAuthFailure(response)) return;
                    throw new Error(`Error HTTP ${response.status}`);
                }

                const rawFormularios = await response.json();
                const formularios = Array.isArray(rawFormularios) ? rawFormularios : [];
                let formData = formularios.find(f => f.year === year && f.month === month);

                if (formData) {
                    currentEditingFormUpdatedAt = formData.updated_at || null;
                    // Normalizar campos para compatibilidad
                    formData = {
                        ...formData,
                        trainingAttendance: formData.trainingAttendance ?? formData.asistencia ?? 0,
                        matches: formData.matches ?? formData.desplazamientos ?? [],
                        transportExpenses: formData.transportExpenses ?? formData.gastosTransporte ?? formData.gastos_transporte ?? [],
                        dietExpenses: formData.dietExpenses ?? formData.gastosDietas ?? formData.gastos_dietas ?? [],
                        residenceAddress: formData.residenceAddress ?? formData.direccionResidencia ?? formData.residence_address ?? '',
                        residenceKm: formData.residenceKm ?? formData.kmResidencia ?? formData.residence_km ?? '',
                        weeksInMonth: formData.weeksInMonth ?? formData.semanas ?? 0
                    };
                    // Almacenar archivos existentes en una variable global accesible, robusto para todos los campos posibles
                    window.existingFilesData = {
                        transport: formData.transportExpenses ? formData.transportExpenses.map(e => {
                            // Extraer la URL del archivo de cualquier campo posible
                            return e.fileUrl || e.url || (typeof e.file === 'string' ? e.file : (e.file && e.file.url ? e.file.url : null)) || null;
                        }) : [],
                        diet: formData.dietExpenses ? formData.dietExpenses.map(e => {
                            return e.fileUrl || e.url || (typeof e.file === 'string' ? e.file : (e.file && e.file.url ? e.file.url : null)) || null;
                        }) : []
                    };
                    window.nextTransportExpenseIndex = window.existingFilesData.transport.length;
window.nextDietExpenseIndex = window.existingFilesData.diet.length;
                    // El mes y el año estarán preestablecidos y solo se podrá editar el resto de campos
                    const modalHtml = `
                        <div id="edit-form-modal" style="position: fixed; top: 50%; left: 50%; transform: translate(-50%, -50%); background: white; padding: 20px; border-radius: 10px; box-shadow: 0 4px 10px rgba(0, 0, 0, 0.2); z-index: 1000; color: black; max-height: 80vh; overflow-y: auto;">
                            <h2>Editar Formulario</h2>
                            <form id="edit-form">
                                <label style="color: black;">Año:</label>
                                <input type="number" id="edit-year" value="${formData.year}" readonly>
                                <label style="color: black;">Mes:</label>
                                <select id="edit-month" disabled>
                                    <option value="${formData.month}" selected>${new Date(0, formData.month).toLocaleString('es-ES', { month: 'long' })}</option>
                                </select>
                                <label style="color: black;">Asistencia entrenamientos y partidos:</label>
                                <input type="number" id="edit-trainingAttendance" value="${formData.trainingAttendance}">
                                <label style="color: black;">Dirección/Población de residencia (mes):</label>
                                <input type="text" id="edit-residenceAddress" value="${formData.residenceAddress}" placeholder="Residencia para este mes">
                                <label style="color: black;">Km hasta el club (mes):</label>
                                <input type="number" id="edit-residenceKm" value="${formData.residenceKm}" placeholder="Km para este mes">
                                <h3>Desplazamientos fuera del club:</h3>
                                <div id="edit-awayMatches">
                                    ${(formData.matches || []).map((match, index) => `
                                        <div id="away-match-${index}">
                                            <label>Fecha:</label>
                                            <input type="date" value="${match.date}">
                                        <label>Localidad:</label>
                                        <input type="text" value="${match.locality}">
                                        <label>Equipo:</label>
                                        <input type="text" value="${match.place}">
                                        <label>Kilómetros:</label>
                                        <input type="number" value="${match.km}">
                                        <button type="button" onclick="removeElement('away-match-${index}')">Eliminar</button>
                                    </div>
                                `).join('')}
                            </div>
                            <button type="button" onclick="addAwayMatch()">Añadir Desplazamiento</button>
                            <h3>Gastos Transporte:</h3>
                            <div id="edit-transportExpenses">
                                ${(formData.transportExpenses || []).map((expense, index) => {
                                    let fileUrl = expense.url || expense.fileUrl || (expense.file ? (typeof expense.file === 'string' ? expense.file : expense.file.url) : null);
                                    let fileName = fileUrl ? fileUrl.split('/').pop() : '';
                                    return `
                                    <div id="transport-expense-${index}" style="border: 1px solid #ddd; padding: 10px; margin-bottom: 10px; border-radius: 5px;" data-file-index="${index}" data-expense-id="${expense.id ?? ''}">
                                        <label>Fecha:</label>
                                        <input type="date" value="${expense.date}">
                                        <label>Concepto:</label>
                                        <input type="text" value="${expense.concept || ''}">
                                        <label>Importe:</label>
                                        <input type="number" value="${expense.amount}">
                                        <label>Ticket/Factura:</label>
                                        <input type="file" accept="image/*,application/pdf">
                                        ${fileUrl && expense.id
    ? `<a href="#" onclick="abrirJustificanteSeguro('transporte', '${expense.id}'); return false;" style="color:#0288d1;">Ver archivo actual</a>`
    : expense.justificanteCaducadoAt
    ? '<span style="color:#888;">Justificante eliminado por caducidad</span>'
    : '<span style="color:#888;">Sin justificante</span>'}
                                        <button type="button" onclick="removeElement('transport-expense-${index}')">Eliminar</button>
                                    </div>
                                    `;
                                }).join('')}
                            </div>
                            <button type="button" onclick="addTransportExpense()">Añadir Gasto Transporte</button>
                            <h3>Gastos en Dietas:</h3>
                            <div id="edit-dietExpenses">
                                ${(formData.dietExpenses || []).map((expense, index) => {
                                    let fileUrl = expense.url || expense.fileUrl || (expense.file ? (typeof expense.file === 'string' ? expense.file : expense.file.url) : null);
                                    let fileName = fileUrl ? fileUrl.split('/').pop() : '';
                                    return `
                                    <div id="diet-expense-${index}" style="border: 1px solid #ddd; padding: 10px; margin-bottom: 10px; border-radius: 5px;" data-file-index="${index}" data-expense-id="${expense.id ?? ''}">
                                        <label>Fecha:</label>
                                        <input type="date" value="${expense.date}">
                                        <label>Concepto:</label>
                                        <input type="text" value="${expense.concept || ''}">
                                        <label>Importe:</label>
                                        <input type="number" value="${expense.amount}">
                                        <label>Ticket/Factura:</label>
                                        <input type="file" accept="image/*,application/pdf">
                                        ${fileUrl && expense.id
    ? `<a href="#" onclick="abrirJustificanteSeguro('dietas', '${expense.id}'); return false;" style="color:#f57c00;">Ver archivo actual</a>`
    : expense.justificanteCaducadoAt
    ? '<span style="color:#888;">Justificante eliminado por caducidad</span>'
    : '<span style="color:#888;">Sin justificante</span>'}
                                        <button type="button" onclick="removeElement('diet-expense-${index}')">Eliminar</button>
                                    </div>
                                    `;
                                }).join('')}
                            </div>
                            <button type="button" onclick="addDietExpense()">Añadir Gasto en Dietas</button>
                            <label>Marcar semanas que tiene el mes:</label>
                            <select id="edit-weeksInMonth">
                                ${[1, 2, 3, 4, 5].map(week => `<option value="${week}" ${week == formData.weeksInMonth ? 'selected' : ''}>${week} semana${week > 1 ? 's' : ''}</option>`).join('')}
                            </select>
                            <div id="edit-resumen-economico" style="margin:20px 0; padding:15px; background:#f4f7fb; border:1px solid #d5e0ed; border-radius:8px; color:#222;">
    <h3 style="margin-top:0;">Resumen economico</h3>
    <p>Coste original: <strong id="edit-coste-original">0,00 EUR</strong></p>
    <p>Coste provisional: <strong id="edit-coste-provisional">0,00 EUR</strong></p>
    <p>Diferencia: <strong id="edit-coste-diferencia">0,00 EUR</strong></p>
</div>
                            <button type="button" onclick="saveEditedForm(event, '${formUser}', ${year}, ${month})">Guardar</button>
                            <button type="button" onclick="closeEditForm()">Cancelar</button>
                        </form>
                    </div>
                `;
                document.body.insertAdjacentHTML('beforeend', modalHtml);

// Inicializar el coste original del formulario
window.importeSemanalFormulario = obtenerImporteSemanalAplicado(formData);
window.costeOriginalFormulario = calcularCosteIndividual(formData);

// Mostrar los importes al abrir el editor
actualizarResumenEconomico();

// Actualizar al cambiar cualquier campo, incluido el selector de semanas
const editorEconomico = document.getElementById('edit-form');

editorEconomico.addEventListener('input', actualizarResumenEconomico);
editorEconomico.addEventListener('change', actualizarResumenEconomico);

// Detectar cuando se anaden o eliminan filas de gastos o desplazamientos
const observadorEconomico = new MutationObserver(actualizarResumenEconomico);

['edit-awayMatches', 'edit-transportExpenses', 'edit-dietExpenses']
    .forEach(id => {
        const contenedor = document.getElementById(id);
        if (contenedor) {
            observadorEconomico.observe(contenedor, { childList: true });
        }
    });

observadorEconomico.observe(editorEconomico, { childList: true });
                }
            } catch (error) {
                console.error('Error cargando formulario:', error);
                notify('Error al cargar el formulario para editar', 'error');
            }
        }

        function addAwayMatch() {
            const container = document.getElementById('edit-awayMatches');
            const index = container.children.length;
            const div = document.createElement('div');
            div.id = `away-match-${index}`;
            div.innerHTML = `
                <label>Fecha:</label>
                <input type="date">
                <label>Localidad:</label>
                <input type="text">
                <label>Equipo:</label>
                <input type="text">
                <label>Kilómetros:</label>
                <input type="number">
                <button type="button" onclick="removeElement('away-match-${index}')">Eliminar</button>
            `;
            container.appendChild(div);
        }

        function addTransportExpense() {
            const container = document.getElementById('edit-transportExpenses');
            const index = window.nextTransportExpenseIndex++;
            if (!window.existingFilesData) window.existingFilesData = { transport: [], diet: [] };
            window.nextTransportExpenseIndex ??= window.existingFilesData.transport.length;

            window.existingFilesData.transport[index] = null;
            
            const div = document.createElement('div');
            div.id = `transport-expense-${index}`;
            div.style.cssText = 'border: 1px solid #ddd; padding: 10px; margin-bottom: 10px; border-radius: 5px;';
            div.setAttribute('data-file-index', index);
            div.innerHTML = `
                <label>Fecha:</label>
                <input type="date">
                <label>Concepto:</label>
                <input type="text">
                <label>Importe:</label>
                <input type="number">
                <label>Ticket/Factura:</label>
                <input type="file" accept="image/*,application/pdf">
                <span style="color:#888;">No hay archivo</span>
                <button type="button" onclick="removeElement('transport-expense-${index}')">Eliminar</button>
            `;
            container.appendChild(div);
        }

        function addDietExpense() {
            const container = document.getElementById('edit-dietExpenses');
            const index = window.nextDietExpenseIndex++;
            if (!window.existingFilesData) window.existingFilesData = { transport: [], diet: [] };
            window.nextDietExpenseIndex ??= window.existingFilesData.diet.length;

            window.existingFilesData.diet[index] = null;
            
            const div = document.createElement('div');
            div.id = `diet-expense-${index}`;
            div.style.cssText = 'border: 1px solid #ddd; padding: 10px; margin-bottom: 10px; border-radius: 5px;';
            div.setAttribute('data-file-index', index);
            div.innerHTML = `
                <label>Fecha:</label>
                <input type="date">
                <label>Concepto:</label>
                <input type="text">
                <label>Importe:</label>
                <input type="number">
                <label>Ticket/Factura:</label>
                <input type="file" accept="image/*,application/pdf">
                <span style="color:#888;">No hay archivo</span>
                <button type="button" onclick="removeElement('diet-expense-${index}')">Eliminar</button>
            `;
            container.appendChild(div);
        }

        function removeElement(elementId) {
            const element = document.getElementById(elementId);
            if (element) {
                element.remove();
            }
        }

        async function saveEditedForm(event, formUser, year, month) {
            try {
                // Mostrar mensaje de progreso
                const saveButton = event.target;
                const originalText = saveButton.textContent;
                saveButton.textContent = 'Guardando...';
                saveButton.disabled = true;

                // Recoger datos del formulario
                const matches = Array.from(document.querySelectorAll('#edit-awayMatches > div')).map(div => {
                    const inputs = div.querySelectorAll('input[type="date"], input[type="text"], input[type="number"]');
                    return {
                        date: inputs[0].value,
                        locality: inputs[1].value,
                        place: inputs[2].value,
                        km: inputs[3].value
                    };
                });
                
                // Recoger gastos de transporte (mantener o subir archivos)
                const transportExpenses = await Promise.all(Array.from(document.querySelectorAll('#edit-transportExpenses > div')).map(async (div, idx) => {
                    const fileIndex = parseInt(div.dataset.fileIndex);
                    const existingFile = window.existingFilesData?.transport?.[fileIndex] || null;
                    const inputs = div.querySelectorAll('input[type="date"], input[type="text"], input[type="number"]');
                    const expense = {
    id: div.dataset.expenseId || null,
    date: inputs[0].value,
    concept: inputs[1].value,
    amount: inputs[2].value
};
                    const fileInput = div.querySelector('input[type="file"]');
                    if (fileInput && fileInput.files && fileInput.files[0]) {
                        // Subir archivo nuevo a Supabase
                        try {
                            const uploadResult = await window.uploadFileToSupabase(
                                fileInput.files[0],
                                formUser,
                                year,
                                month,
                                'transporte',
                                window.buildFormTicketBaseName?.(
                                getUserDisplayName(formUser),
                                    year,
                                    month,
                                    `transporte_${idx + 1}`
                                ) || ''
                            );
                            if (uploadResult && uploadResult.url) {
                                expense.fileUrl = uploadResult.url;
                                expense.file = uploadResult.url;
                                expense.url = uploadResult.url;
                            }
                        } catch (e) {
                            throw new Error('Error subiendo archivo de transporte: ' + e.message);
                        }
                    } else if (existingFile) {
                        // Guardar la URL anterior en todos los campos posibles
                        expense.fileUrl = existingFile;
                        expense.file = existingFile;
                        expense.url = existingFile;
                    }
                    return expense;
                }));

                // Recoger gastos de dietas (mantener o subir archivos)
                const dietExpenses = await Promise.all(Array.from(document.querySelectorAll('#edit-dietExpenses > div')).map(async (div, idx) => {
                    const fileIndex = parseInt(div.dataset.fileIndex);
                    const existingFile = window.existingFilesData?.diet?.[fileIndex] || null;
                    const inputs = div.querySelectorAll('input[type="date"], input[type="text"], input[type="number"]');
                    const expense = {
    id: div.dataset.expenseId || null,
    date: inputs[0].value,
    concept: inputs[1].value,
    amount: inputs[2].value
};
                    const fileInput = div.querySelector('input[type="file"]');
                    if (fileInput && fileInput.files && fileInput.files[0]) {
                        // Subir archivo nuevo a Supabase
                        try {
                            const uploadResult = await window.uploadFileToSupabase(
                                fileInput.files[0],
                                formUser,
                                year,
                                month,
                                'dietas',
                                window.buildFormTicketBaseName?.(
                                    getUserDisplayName(formUser),
                                    year,
                                    month,
                                    `dieta_${idx + 1}`
                                ) || ''
                            );
                            if (uploadResult && uploadResult.url) {
                                expense.fileUrl = uploadResult.url;
                                expense.file = uploadResult.url;
                                expense.url = uploadResult.url;
                            }
                        } catch (e) {
                            throw new Error('Error subiendo archivo de dietas: ' + e.message);
                        }
                    } else if (existingFile) {
                        // Guardar la URL anterior en todos los campos posibles
                        expense.fileUrl = existingFile;
                        expense.file = existingFile;
                        expense.url = existingFile;
                    }
                    return expense;
                }));

                const updatedFormData = {
                    username: formUser,
                    year: Number(year),
                    month: Number(month),
                    asistencia: document.getElementById('edit-trainingAttendance').value,
                    residenceAddress: document.getElementById('edit-residenceAddress').value.trim(),
                    residenceKm: document.getElementById('edit-residenceKm').value,
                    desplazamientos: matches,
                    gastosTransporte: transportExpenses,
                    gastosDietas: dietExpenses,
                    semanas: document.getElementById('edit-weeksInMonth').value,
                    expectedUpdatedAt: currentEditingFormUpdatedAt
                };

                console.log('💾 Guardando formulario editado:', updatedFormData);

                const response = await fetch('/api/formularios', {
                    method: 'POST',
                    headers: getAuthHeaders({ 'Content-Type': 'application/json' }),
                    body: JSON.stringify(updatedFormData)
                });

                if (response.ok) {
                    notify('Formulario actualizado exitosamente.', 'success');
                    loadForms();
                    closeEditForm();
                } else {
                    if (handleAuthFailure(response)) return;

                    let errorData = {};
                    try {
                        errorData = await response.json();
                    } catch (_) {
                        errorData = {};
                    }
                    console.error('Error del servidor:', errorData);
                    notify(response.status === 409
                        ? (errorData.message || 'El formulario cambió desde que lo abriste. Tus cambios siguen en pantalla; cópialos antes de actualizar.')
                        : ('Error al actualizar el formulario: ' + (errorData.message || 'Error desconocido')), 'error');
                    saveButton.textContent = originalText;
                    saveButton.disabled = false;
                }
            } catch (error) {
                console.error('Error guardando formulario:', error);
                notify('Error al guardar el formulario: ' + error.message, 'error');
                const saveButton = document.querySelector('#edit-form button[onclick*="saveEditedForm"]');
                if (saveButton) {
                    saveButton.textContent = 'Guardar';
                    saveButton.disabled = false;
                }
            }
        }

        function closeEditForm() {
            const modal = document.getElementById('edit-form-modal');
            if (modal) {
                modal.remove();
            }
            currentEditingFormUpdatedAt = null;
        }

        async function deleteForm(formUser, year, month) {
            const accepted = await confirmAction(
                '¿Estás seguro de que quieres borrar este formulario?',
                { title: 'Borrar formulario', confirmText: 'Borrar', cancelText: 'Cancelar', danger: true }
            );
            if (accepted) {
                try {
                    const response = await fetch(`/api/formularios/${formUser}/${year}/${month}`, {
                        method: 'DELETE',
                        headers: getAuthHeaders()
                    });
                    
                    if (response.ok) {
                        loadForms();
                        notify('Formulario borrado exitosamente.', 'success');
                    } else {
                        if (handleAuthFailure(response)) return;
                        notify('Error al borrar el formulario.', 'error');
                    }
                } catch (error) {
                    console.error('Error eliminando formulario:', error);
                    notify('Error al borrar el formulario.', 'error');
                }
            }
        }
        async function descargarTicketsZIP() {
    const year = document.getElementById('filter-year').value;
    const month = document.getElementById('filter-month').value;
    const username = document.getElementById('filter-username').value;

    if (year === 'all') {
        notify('Selecciona un año para descargar los justificantes.', 'error');
        return;
    }

    const button = document.getElementById('download-tickets-zip');

    try {
        button.disabled = true;
        button.textContent = '⏳ Preparando ZIP...';

        const params = new URLSearchParams({
            year,
            month,
            username
        });

        const response = await fetch(
            `/api/formularios/tickets/zip?${params.toString()}`,
            {
                headers: getAuthHeaders()
            }
        );

        if (!response.ok) {
            if (handleAuthFailure(response)) return;

            const error = await response.json().catch(() => ({}));
            throw new Error(error.message || 'Error al descargar justificantes');
        }

        const blob = await response.blob();
        const url = URL.createObjectURL(blob);

        const link = document.createElement('a');
        link.href = url;
        link.download = `Justificantes_${year}_${month === 'all' ? 'Todos' : Number(month) + 1}.zip`;

        document.body.appendChild(link);
        link.click();
        link.remove();

        URL.revokeObjectURL(url);

        notify('Justificantes descargados correctamente.', 'success');

    } catch (error) {
        console.error('Error descargando ZIP:', error);
        notify(error.message, 'error');

    } finally {
        button.disabled = false;
        button.textContent = '📦 Descargar tickets ZIP';
    }
}

window.descargarTicketsZIP = descargarTicketsZIP;
async function loadClubYears() {
    const yearFilter = document.getElementById('filter-year');

    yearFilter.innerHTML = '<option value="all">Todos</option>';

    try {
        const response = await fetch('/api/clubs/me', {
            headers: getAuthHeaders()
        });

        if (!response.ok) {
            if (handleAuthFailure(response)) return;
            throw new Error(`Error HTTP ${response.status}`);
        }

        const club = await response.json();

        const currentYear = new Date().getFullYear();
        const startYear = Number(
            String(club.created_at || '').slice(0, 4)
        );

        if (!Number.isInteger(startYear) ||
            startYear < 1900 ||
            startYear > currentYear) {
            throw new Error('Fecha de incorporación no válida');
        }

        for (let year = startYear; year <= currentYear; year++) {
            const option = document.createElement('option');
            option.value = String(year);
            option.textContent = String(year);
            yearFilter.appendChild(option);
        }

    } catch (error) {
        console.error('Error cargando años del club:', error);
        notify('No se han podido cargar los años del club.', 'error');
    }
}
async function initializePage() {
    await loadUsers();
    await loadClubYears();
    allFormularios = [];
    document.getElementById('forms-table-body').innerHTML = '';

    const zipButton = document.getElementById('download-tickets-zip');
    const correctionsHistoryControl = document.getElementById('corrections-history-control');
    const role = String(currentUserData?.role || '').toLowerCase().trim();
    const esResponsable = ['lider', 'administrador'].includes(role);

    if (zipButton) {
        zipButton.disabled = !esResponsable;
    }
    // Historial de correcciones reservado para futuras mejoras.
    // Se mantiene el registro de auditoría en la base de datos.
    if (correctionsHistoryControl) {
        correctionsHistoryControl.hidden = true;
    }

    const correctionsHistorySection =
        document.getElementById('corrections-history');

    if (correctionsHistorySection) {
        correctionsHistorySection.hidden = true;
    }
}

        initializePage();

        // Añadir función global para el botón desplegable
        function toggleDetails(id) {
            const el = document.getElementById(id);
            if (el) {
                el.style.display = el.style.display === 'none' ? 'block' : 'none';
            }
        }
        function obtenerImporteSemanalAplicado(formData) {
    const valor = formData.importeSemanalAplicado
        ?? formData.importe_semanal_aplicado;

    if (
        (typeof valor !== 'number' &&
         typeof valor !== 'string') ||
        !/^\d+(?:\.\d{1,2})?$/.test(String(valor))
    ) {
        throw new Error('Importe semanal aplicado no válido');
    }

    const importe = Number(valor);

    if (
        !Number.isFinite(importe) ||
        importe < 0 ||
        importe > 99999999.99
    ) {
        throw new Error('Importe semanal aplicado fuera de rango');
    }

    return importe;
}
function calcularCosteIndividual(formData) {
    const numero = valor => Number.parseFloat(valor) || 0;

    const kmPartidos = (formData.matches || []).reduce(
        (total, partido) => total + numero(partido.km) * 2, 0
    );

    const kmEntrenamientos =
        numero(formData.residenceKm) * 2 *
        (Number.parseInt(formData.trainingAttendance, 10) || 0);

    const importeSemanal = obtenerImporteSemanalAplicado(formData);

const dietasSemanales =
    (Number.parseInt(formData.weeksInMonth, 10) || 0) *
    importeSemanal;

    const transporte = (formData.transportExpenses || []).reduce(
        (total, gasto) => total + numero(gasto.amount), 0
    );

    const dietasAdicionales = (formData.dietExpenses || []).reduce(
        (total, gasto) => total + numero(gasto.amount), 0
    );

    return (
        (kmPartidos + kmEntrenamientos) * 0.26 +
        dietasSemanales +
        transporte +
        dietasAdicionales
    );
}
function actualizarResumenEconomico() {
    const modal = document.getElementById('edit-form-modal');
    if (!modal) return;

    const numero = valor => Number.parseFloat(valor) || 0;

    const matches = Array.from(
        modal.querySelectorAll('#edit-awayMatches > div')
    ).map(div => ({
        km: div.querySelectorAll('input[type="number"]')[0]?.value || 0
    }));

    const leerGastos = selector =>
        Array.from(modal.querySelectorAll(selector)).map(div => ({
            amount: div.querySelector('input[type="number"]')?.value || 0
        }));

    const datos = {
    importeSemanalAplicado: window.importeSemanalFormulario,
    matches,
        residenceKm: document.getElementById('edit-residenceKm')?.value || 0,
        trainingAttendance: document.getElementById('edit-trainingAttendance')?.value || 0,
        weeksInMonth: document.getElementById('edit-weeksInMonth')?.value || 0,
        transportExpenses: leerGastos('#edit-transportExpenses > div'),
        dietExpenses: leerGastos('#edit-dietExpenses > div')
    };

    const provisional = calcularCosteIndividual(datos);
    const original = Number(window.costeOriginalFormulario) || 0;
    const diferencia = provisional - original;

    const formato = valor => valor.toLocaleString('es-ES', {
        style: 'currency',
        currency: 'EUR'
    });

    document.getElementById('edit-coste-original').textContent = formato(original);
    document.getElementById('edit-coste-provisional').textContent = formato(provisional);

    const elementoDiferencia = document.getElementById('edit-coste-diferencia');
    elementoDiferencia.textContent =
        (diferencia > 0 ? '+' : '') + formato(diferencia);

    elementoDiferencia.style.color =
        diferencia > 0 ? '#c62828' :
        diferencia < 0 ? '#2e7d32' : '#333';
}
