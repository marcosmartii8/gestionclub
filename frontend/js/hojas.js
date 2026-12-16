 function goBack() {
            const params = new URLSearchParams(window.location.search);
            const username = localStorage.getItem('username') || params.get('nombre');
            window.location.href = `interfaz_personalizada.html?nombre=${encodeURIComponent(username)}`;
        }

        function getAuthHeaders(extraHeaders = {}) {
            if (window.AuthUtils && typeof window.AuthUtils.getAuthHeaders === 'function') {
                return window.AuthUtils.getAuthHeaders({ userHint: sessionUsername, extraHeaders });
            }

            return { ...extraHeaders };
        }
        function comprobarEspacioFilaPDF(doc, posicionY, alturaFila) {
    const limiteInferior = doc.internal.pageSize.getHeight() - 15;

    if (posicionY + alturaFila + 7 <= limiteInferior) {
        return posicionY;
    }

    doc.addPage();

    const y = 20;

    doc.setFontSize(10);
    doc.setFont("helvetica", "bold");
    doc.setTextColor(0, 77, 64);
    doc.setFillColor(224, 247, 250);

    doc.rect(8, y - 5, 40, 8, 'F');
    doc.rect(53, y - 5, 60, 8, 'F');
    doc.rect(118, y - 5, 40, 8, 'F');

    doc.text("Fecha", 10, y);
    doc.text("Concepto", 55, y);
    doc.text("Importe (€)", 120, y);

    return y + 7;
}
        function dibujarFilaGastoPDF(doc, posicionY, exp, idx) {
    doc.setFontSize(10);
    doc.setFont("helvetica", "bold");

    const conceptoLineas = doc.splitTextToSize(
        String(exp.concept || ''), 55
    );

    if (conceptoLineas.length === 0) {
        conceptoLineas.push('');
    }

    const alturaLinea = 4.5;
    const limiteInferior = doc.internal.pageSize.getHeight() - 15;

    const maxLineasPagina = Math.max(
        1,
        Math.floor((limiteInferior - 27 - 14) / alturaLinea) + 1
    );

    for (let inicio = 0; inicio < conceptoLineas.length; inicio += maxLineasPagina) {
        const fragmento = conceptoLineas.slice(
            inicio,
            inicio + maxLineasPagina
        );

        const alturaFila = 7 + (fragmento.length - 1) * alturaLinea;

        posicionY = comprobarEspacioFilaPDF(
            doc, posicionY, alturaFila
        );

        if (idx % 2 === 0) {
            doc.setFillColor(249, 249, 249);
        } else {
            doc.setFillColor(224, 247, 250);
        }

        doc.rect(8, posicionY - 4, 40, alturaFila, 'F');
        doc.rect(53, posicionY - 4, 60, alturaFila, 'F');
        doc.rect(118, posicionY - 4, 40, alturaFila, 'F');

        doc.setTextColor(44, 62, 80);

        if (inicio === 0) {
            doc.text(
                String(exp.date || ''),
                10, posicionY,
                { maxWidth: 35 }
            );

            doc.text(
                String((parseFloat(exp.amount) || 0).toFixed(2)),
                120, posicionY,
                { maxWidth: 35 }
            );
        }

        fragmento.forEach((linea, indice) => {
            doc.text(
                linea,
                55,
                posicionY + indice * alturaLinea
            );
        });

        posicionY += alturaFila;
    }

    return posicionY;
}
        // --- Lógica principal ---
        // 1. Obtener usuarios con formularios
        const userSelect = document.getElementById('user-select');
        const formSelect = document.getElementById('form-select');
        const formsSection = document.getElementById('forms-section');
        const formDetails = document.getElementById('form-details');
        const generatePdfBtn = document.getElementById('generate-pdf-btn');

        // Obtener usuario en sesión y su código de club
        const params = new URLSearchParams(window.location.search);
        const sessionUsername = localStorage.getItem('username') || params.get('nombre');
        const sessionUserData = JSON.parse(localStorage.getItem(sessionUsername)) || {};

        function getSessionClubCode() {
            const currentUser = JSON.parse(localStorage.getItem(sessionUsername)) || sessionUserData || {};
            return currentUser.clubCode || localStorage.getItem('clubCode') || sessionUserData.clubCode || '';
        }

        function splitAddressAndEmail(addressValue, emailValue) {
            const cleanAddress = (addressValue || '').toString().replace(/\s+/g, ' ').trim();
            const cleanEmail = (emailValue || '').toString().trim();
            const mergedMatch = cleanAddress.match(/^(.*?)(?:\s*)correo\s*electr[oó]nico\s*:\s*(.+)$/i);
            const markerMatch = cleanAddress.match(/^(.*?)(?:\s*)correo\b\s*:?(.*)$/i);

            if (!mergedMatch) {
                if (markerMatch) {
                    const markerAddress = (markerMatch[1] || '').trim();
                    const markerTail = (markerMatch[2] || '')
                        .replace(/^\s*electr[oó]nico\s*:?\s*/i, '')
                        .trim();

                    return {
                        address: markerAddress,
                        email: cleanEmail || markerTail
                    };
                }

                return {
                    address: cleanAddress,
                    email: cleanEmail
                };
            }

            return {
                address: (mergedMatch[1] || '').trim(),
                email: cleanEmail || (mergedMatch[2] || '').trim()
            };
        }

        // Map: username -> array de { year, month, formData }
        let userFormsMap = Object.create(null);
        const clubPresidentCache = {};

        async function getClubPresident(clubCode) {
            if (!clubCode) return { name: '', dni: '' };
            if (clubPresidentCache[clubCode]) return clubPresidentCache[clubCode];

            try {
                const response = await fetch('/api/clubs/me', {
                    headers: getAuthHeaders()
                });

                if (!response.ok) return { name: '', dni: '' };

                const club = await response.json();

                if (club.club_code !== clubCode) {
                    return { name: '', dni: '' };
                }

                const president = {
                    name: club.nom_presidente || '',
                    dni: club.dni_presidente || ''
                };

                clubPresidentCache[clubCode] = president;
                return president;
            } catch (error) {
                console.error('Error obteniendo datos del presidente:', error);
                return { name: '', dni: '' };
            }
        }

        async function cargarFormularios() {
            try {
                const response = await fetch('/api/formularios', {
                    headers: getAuthHeaders()
                });
                if (!response.ok) throw new Error('No se pudieron cargar los formularios');
                const formularios = await response.json();
                
                userFormsMap = Object.create(null);
                
                // Filtrar formularios del mismo club y agrupar por usuario
                for (const formData of formularios) {
                    if (formData.clubCode === getSessionClubCode()) {
                        const username = formData.username;
                        if (!userFormsMap[username]) userFormsMap[username] = [];
                        userFormsMap[username].push({
                            year: formData.year,
                            month: formData.month,
                            formData: formData
                        });
                    }
                }

                // Llenar select de usuarios (solo los del mismo club)
                userSelect.innerHTML = '<option value="">-- Selecciona usuario --</option>';
                Object.keys(userFormsMap).forEach(username => {
                    const option = document.createElement('option');
                    option.value = username;
                    option.textContent = username;
                    userSelect.appendChild(option);
                });
            } catch (error) {
                console.error('Error cargando formularios:', error);
                alert('Error al cargar los formularios');
            }
        }

        // La descarga firmada siempre la genera y autoriza el servidor.
        const signedActions = document.getElementById('signed-pdf-actions');
        const signedButton = document.getElementById('generate-signed-pdf-btn');
        const signedStatus = document.getElementById('signed-pdf-status');
        let selectionVersion = 0;
        let signedSelection = null;
        let signedBusy = false;

        function isOrdinaryLeader() {
            const code = localStorage.getItem('clubCode') || '';
            return localStorage.getItem('role') === 'lider' &&
                localStorage.getItem('username') === sessionUsername &&
                !!localStorage.getItem('accessToken') && !!code &&
                code.toUpperCase() !== 'SUPERADMIN';
        }

        function setSignedStatus(message, type = '') {
            signedStatus.textContent = message;
            signedStatus.className = 'signed-pdf-status' + (type ? ' ' + type : '');
        }

        function resetSignedSelection() {
            selectionVersion++;
            signedSelection = null;
            signedActions.hidden = true;
            signedButton.disabled = true;
            setSignedStatus('');
        }

        function showSignedSelection(formData, version) {
            const id = Number(formData.id);
            if (!isOrdinaryLeader() || !Number.isSafeInteger(id) || id <= 0 ||
                formData.clubCode !== localStorage.getItem('clubCode')) return;
            signedSelection = { id, version, completed: formData.completed === true || formData.completado === true };
            signedActions.hidden = false;
            signedButton.disabled = signedBusy || !signedSelection.completed;
            if (!signedSelection.completed) {
                setSignedStatus('Este formulario no está completado. Puedes generar la hoja para firma manual.', 'warning');
            } else {
                setSignedStatus('El servidor comprobará la firma vigente y si todas las correcciones han sido revisadas.');
            }
        }

        signedButton.addEventListener('click', async () => {
            if (signedBusy || !signedSelection || !signedSelection.completed || !isOrdinaryLeader()) return;
            const selected = signedSelection;
            const token = localStorage.getItem('accessToken');
            const clubCode = localStorage.getItem('clubCode');
            const stillSelected = () => signedSelection === selected && selected.version === selectionVersion &&
                isOrdinaryLeader() && localStorage.getItem('accessToken') === token && localStorage.getItem('clubCode') === clubCode;
            signedBusy = true;
            signedButton.disabled = true;
            userSelect.disabled = true;
            formSelect.disabled = true;
            generatePdfBtn.disabled = true;
            setSignedStatus('Comprobando la autorización y generando el PDF…');
            try {
                const response = await fetch('/api/formularios/' + selected.id + '/hoja-gastos-firmada', {
                    headers: getAuthHeaders(), cache: 'no-store'
                });
                if (!stillSelected()) return;
                if (response.status === 401) {
                    window.AuthUtils.handleAuthFailure(response);
                    return;
                }
                if (!response.ok) {
                    const error = await response.json().catch(() => ({}));
                    if (!stillSelected()) return;
                    if (response.status === 409 && error.code === 'FIRMA_MANUAL_REQUERIDA') {
                        setSignedStatus('No se cumplen las condiciones de firma automática. Utiliza el botón de PDF para firma manual o revisa el formulario y la firma vigente.', 'warning');
                    } else if (response.status === 403) {
                        setSignedStatus('No tienes autorización para generar esta hoja firmada.', 'error');
                    } else {
                        setSignedStatus(error.message || 'No se pudo generar el PDF firmado. Actualiza la información e inténtalo de nuevo.', 'error');
                    }
                    return;
                }
                const blob = await response.blob();
                if (blob.type !== 'application/pdf' || !blob.size || await blob.slice(0, 5).text() !== '%PDF-') {
                    throw new Error('La respuesta del servidor no es un PDF válido.');
                }
                if (!stillSelected()) return;
                const url = URL.createObjectURL(blob);
                const link = document.createElement('a');
                link.href = url;
                link.download = 'hoja_gastos_firmada_' + selected.id + '.pdf';
                document.body.appendChild(link);
                link.click();
                link.remove();
                setTimeout(() => URL.revokeObjectURL(url), 30000);
                setSignedStatus('PDF con firma autorizada descargado. El solicitante debe firmarlo manualmente.', 'success');
            } catch (error) {
                if (stillSelected()) setSignedStatus(error.message || 'Error al descargar la hoja firmada.', 'error');
            } finally {
                signedBusy = false;
                userSelect.disabled = false;
                formSelect.disabled = false;
                generatePdfBtn.disabled = false;
                signedButton.disabled = !signedSelection || !signedSelection.completed || !isOrdinaryLeader();
            }
        });

        window.addEventListener('storage', () => {
            if (!isOrdinaryLeader()) resetSignedSelection();
        });

        // Escapar la vista de detalles: los datos de usuario y formulario no son HTML.
        function escapeDetail(value) {
            return String(value ?? '').replace(/[&<>"']/g, char => ({
                '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'
            })[char]);
        }

        function safeTicketLink(value, label) {
            if (!value) return '';
            try {
                const url = new URL(String(value), window.location.href);
                if (!['https:', 'http:'].includes(url.protocol)) return '';
                return '<a href="' + escapeDetail(url.href) + '" target="_blank" rel="noopener noreferrer" style="color:#26a69a;">' + label + '</a><br>';
            } catch (_) { return ''; }
        }

        userSelect.addEventListener('change', function() {
            resetSignedSelection();
            formSelect.innerHTML = '<option value="">-- Selecciona formulario --</option>';
            formDetails.innerHTML = '';
            generatePdfBtn.style.display = 'none';
            if (this.value && userFormsMap[this.value]) {
                formsSection.style.display = '';
                // Llenar select de formularios
                userFormsMap[this.value].forEach((f, index) => {
                    const opt = document.createElement('option');
                    opt.value = index; // Usar índice como valor
                    opt.textContent = `Año: ${f.year}, Mes: ${new Date(0, f.month).toLocaleString('es-ES', { month: 'long' })}`;
                    formSelect.appendChild(opt);
                });
            } else {
                formsSection.style.display = 'none';
            }
        });

        formSelect.addEventListener('change', async function() {
            resetSignedSelection();
            const currentVersion = selectionVersion;
            formDetails.innerHTML = '';
            generatePdfBtn.style.display = 'none';
            if (this.value !== '') {
                const username = userSelect.value;
                const formIndex = parseInt(this.value);
                const selectedForm = userFormsMap[username]?.[formIndex];
                if (!selectedForm) return;
                const formData = selectedForm.formData;
                
                try {
                    // Obtener datos del usuario desde la API
                    const userResponse = await fetch(`/api/users/${encodeURIComponent(username)}`, {
                        headers: getAuthHeaders()
                    });
                    if (!userResponse.ok) throw new Error('No se pudieron cargar los datos del usuario');
                    const userData = userResponse.ok ? await userResponse.json() : {};
                    const residenceAddress = (formData.residenceAddress ?? formData.direccionResidencia ?? userData.address) || '';
                    const residenceKmRaw = formData.residenceKm ?? formData.kmResidencia ?? userData.km;
                    const residenceKm = residenceKmRaw !== undefined && residenceKmRaw !== null ? String(residenceKmRaw) : '';
                    
                    const year = formData.year;
                    const month = formData.month;
                // Mostrar detalles
                // Obtener nombre y dni del presidente según clubCode
                let presidenteHtml = '';

                try {
                    const president = await getClubPresident(userData.clubCode);

                    if (president.name) {
                        presidenteHtml += `<p><strong>Presidente:</strong> ${escapeDetail(president.name)}</p>`;
                    }

                    if (president.dni) {
                        presidenteHtml += `<p><strong>DNI Presidente:</strong> ${escapeDetail(president.dni)}</p>`;
                    }
                } catch (error) {
                    presidenteHtml = '';
                }
                if (selectionVersion !== currentVersion) return;
                formDetails.innerHTML = `
                    <h3>Datos del Usuario</h3>
                    <div style="display: flex; flex-wrap: wrap; gap: 30px;">
                        <div style="flex:1; min-width:220px;">
                            <p><strong>Nombre de Usuario:</strong> ${escapeDetail(userData.username || '')}</p>
                            <p><strong>Nombre Completo:</strong> ${escapeDetail(userData.fullName || '')}</p>
                            <p><strong>Correo Electrónico:</strong> ${escapeDetail(userData.email || '')}</p>
                        </div>
                        <div style="flex:1; min-width:220px;">
                            <p><strong>DNI:</strong> ${escapeDetail(userData.dni || '')}</p>
                            <p><strong>Dirección:</strong> ${escapeDetail(residenceAddress)}</p>
                            <p><strong>Kilómetros:</strong> ${escapeDetail(residenceKm)}</p>
                        </div>
                    </div>
                    <h3>Datos del Formulario</h3>
                    <table class="form-table">
                        <tr><th>Año</th><td>${escapeDetail(year || '')}</td></tr>
                        <tr><th>Mes</th><td>${
                            (typeof month !== 'undefined' && month !== '') 
                                ? new Date(0, month).toLocaleString('es-ES', { month: 'long' }) 
                                : ''
                        }</td></tr>
                        <tr><th>Asistencia entrenamientos y partidos</th><td>${escapeDetail(formData.trainingAttendance || '')}</td></tr>
                        <tr><th>Desplazamientos fuera del club</th><td>${escapeDetail(formData.matches?.length || 0)}</td></tr>
                        <tr><th>Detalles de partidos</th><td>
                            <ul style="text-align:left; margin:0; padding-left:18px;">
                                ${(formData.matches || []).map(match => `<li>Fecha: <b>${escapeDetail(match.date)}</b>, Localidad: <b>${escapeDetail(match.locality)}</b>, Equipo: <b>${escapeDetail(match.place)}</b>, Km: <b>${escapeDetail(match.km)}</b></li>`).join('')}
                            </ul>
                        </td></tr>
                        <tr><th>Gasto Transporte</th><td>${escapeDetail(formData.transportExpenses?.length || 0)}</td></tr>
                        <tr><th>Detalles Gasto Transporte</th><td>
                            <ul style="text-align:left; margin:0; padding-left:18px;">
                                ${(formData.transportExpenses || []).map(exp => `<li>Fecha: <b>${escapeDetail(exp.date)}</b>, Importe: <b>${escapeDetail(exp.amount)}</b></li>`).join('')}
                            </ul>
                        </td></tr>
                        <tr><th>Gasto en Dietas</th><td>${escapeDetail(formData.dietExpenses?.length || 0)}</td></tr>
                        <tr><th>Detalles Gasto en Dietas</th><td>
                            <ul style="text-align:left; margin:0; padding-left:18px;">
                                ${(formData.dietExpenses || []).map(exp => `<li>Fecha: <b>${escapeDetail(exp.date)}</b>, Importe: <b>${escapeDetail(exp.amount)}</b></li>`).join('')}
                            </ul>
                        </td></tr>
                        <tr><th>Semanas en el mes</th><td>${escapeDetail(formData.weeksInMonth || '')}</td></tr>
                        <tr>
                            <th>Tickets</th>
                            <td>
                                ${safeTicketLink(formData.transportTicket, 'Ticket Transporte')}
                                ${safeTicketLink(formData.dietTicket, 'Ticket Dietas') || 'No disponible'}
                            </td>
                        </tr>
                    </table>
                    <div id="presidente-details">${presidenteHtml}</div>
                `;
                generatePdfBtn.style.display = '';
                showSignedSelection(formData, currentVersion);
                } catch (error) {
                    if (selectionVersion !== currentVersion) return;
                    console.error('Error cargando datos:', error);
                    alert('Error al cargar los datos del formulario');
                }
            }
        });

        generatePdfBtn.addEventListener('click', async function() {
            const username = userSelect.value;
            const formIndex = parseInt(formSelect.value);
            if (!username || formSelect.value === '') return;
            
            try {
                const selectedForm = userFormsMap[username][formIndex];
                const formData = selectedForm.formData;
                
                // Obtener datos del usuario desde la API
                const userResponse = await fetch(`/api/users/${username}`, {
                    headers: getAuthHeaders()
                });
                const userData = userResponse.ok ? await userResponse.json() : {};
                const president = await getClubPresident(userData.clubCode);
                const residenceAddress = (formData.residenceAddress ?? formData.direccionResidencia ?? userData.address) || '';
                const residenceKmRaw = formData.residenceKm ?? formData.kmResidencia ?? userData.km;
                const residenceKm = residenceKmRaw !== undefined && residenceKmRaw !== null ? String(residenceKmRaw) : '';
                const contactData = splitAddressAndEmail(residenceAddress, userData.email);

                const year = formData.year;
                const month = formData.month;

            // Obtener nombre del club personalizado desde la API
            let clubName = "Club no identificado";

            try {
                const clubResponse = await fetch('/api/clubs/me', {
                    headers: getAuthHeaders()
                });

                if (clubResponse.ok) {
                    const club = await clubResponse.json();
                    clubName = club.club_name || userData.clubCode || "Club no identificado";
                } else if (userData.clubCode) {
                    clubName = userData.clubCode;
                }
            } catch (error) {
                console.error('Error al cargar el nombre del club:', error);

                if (userData.clubCode) {
                    clubName = userData.clubCode;
                }
            }
            const cif = userData.clubCode || '';

            // Preparar datos de desplazamientos
            const matches = (formData.matches || []);
            let totalKm = 0;
            const matchRows = matches.map(match => {
                const kmIdaVuelta = (parseFloat(match.km) || 0) * 2;
                totalKm += kmIdaVuelta;
                return [
                    match.date || '',
                    match.locality || '',
                    kmIdaVuelta.toFixed(2)
                ];
            });
            const importeKm = (totalKm * 0.26).toFixed(2);

            // Gasto por dietas
            const semanas = parseInt(formData.weeksInMonth) || 0;
            const valorImporte = formData.importeSemanalAplicado
    ?? formData.importe_semanal_aplicado;

if (
    (typeof valorImporte !== 'number' &&
     typeof valorImporte !== 'string') ||
    !/^\d+(?:\.\d{1,2})?$/.test(String(valorImporte))
) {
    throw new Error('Importe semanal aplicado no válido');
}

const importeSemanal = Number(valorImporte);

if (
    !Number.isFinite(importeSemanal) ||
    importeSemanal < 0 ||
    importeSemanal > 99999999.99
) {
    throw new Error('Importe semanal aplicado fuera de rango');
}

const importeDietas = (semanas * importeSemanal).toFixed(2);

            // Tabla de gastos de transporte
            const transportExpenses = (formData.transportExpenses || []);
            let totalGastoTransporte = 0;
            const transportRows = transportExpenses.map(exp => {
                const amount = parseFloat(exp.amount) || 0;
                totalGastoTransporte += amount;
                return [
                    exp.date || '',
                    amount.toFixed(2)
                ];
            });

            // Preparar datos de gastos en dietas
            const dietExpenses = (formData.dietExpenses || []);
            let totalGastoDietas = 0;
            const dietRows = dietExpenses.map(exp => {
                const amount = parseFloat(exp.amount) || 0;
                totalGastoDietas += amount;
                return [
                    exp.date || '',
                    amount.toFixed(2)
                ];
            });

            // Cálculo de recorrido y gasto en recorrido
            const kmClub = parseFloat(residenceKm) || 0;
            const asistencia = parseInt(formData.trainingAttendance) || 0;
            const recorrido = kmClub * 2 * asistencia;
            const gastoRecorrido = (recorrido * 0.26).toFixed(2);

            // Calcular total de gastos
            const totalGastos = (
                parseFloat(importeKm) +
                parseFloat(gastoRecorrido) +
                parseFloat(totalGastoTransporte) +
                parseFloat(importeDietas) +
                parseFloat(totalGastoDietas)
            ).toFixed(2);

            // Generar PDF tipo contrato con estilo visual mejorado
            const { jsPDF } = window.jspdf;
            // --- Ajuste dinámico de fuente para que todo quepa en una hoja ---
            const PAGE_HEIGHT = 297; // A4 vertical mm
            const PAGE_WIDTH = 210;
            let minFontSize = 7;
            let maxFontSize = 14;
            let fontSize = maxFontSize;
            let fits = false;
            let doc, y;

            function estimateWrappedLines(text, charsPerLine) {
                const safeText = (text || '').toString();
                if (!safeText) return 1;
                return Math.max(1, Math.ceil(safeText.length / charsPerLine));
            }

            // Función para estimar el alto total del contenido
            function estimateContentHeight(fontSize) {
                let baseY = 15;
                let y = baseY;
                const scale = (fontSize / 11);
                const addressLineCount = estimateWrappedLines(`Dirección: ${contactData.address || ''}`, 82);
                const emailLineCount = estimateWrappedLines(`Correo electrónico: ${contactData.email || ''}`, 82);
                const infoBoxHeight = (36 * scale)
                    + ((addressLineCount - 1) * 6 * scale)
                    + ((emailLineCount - 1) * 6 * scale);
                y += 8; // título
                y += 7; // club
                y += 10; // cif
                y += infoBoxHeight + (2 * scale); // datos solicitante
                y += 15; // resumen recorridos
                y += 10; // resumen recorridos info
                // Tabla de desplazamientos
                let matchRowsCount = matchRows.length + 3; // filas + totales
                y += 7 + matchRowsCount * 7 * (fontSize / 10) + 3;
                // Estimar altura de las filas con conceptos largos
const estimarAlturaGastos = gastos => {
    return gastos.reduce((total, gasto) => {
        const lineas = estimateWrappedLines(gasto.concept, 25);
        return total + 7 + (lineas - 1) * 4.5;
    }, 0);
};

// Tabla de transporte
if (transportRows.length > 0) {
    y += 30 + estimarAlturaGastos(
        formData.transportExpenses || []
    );
} else {
    y += 5;
}

// Tabla de dietas
if (dietRows.length > 0) {
    y += 30 + estimarAlturaGastos(
        formData.dietExpenses || []
    );
} else {
    y += 5;
}
                // Bloque de dietas sin justificación, siempre visible
                y += 13;
                y += 10; // total gastos
                y += 20; // firmas
                y += 10; // nombre/dni
                y += 12; // fecha
                return y;
            }

            // Buscar el tamaño de fuente adecuado
            while (!fits && fontSize >= minFontSize) {
                let estimatedHeight = estimateContentHeight(fontSize);
                if (estimatedHeight < PAGE_HEIGHT - 10) {
                    fits = true;
                } else {
                    fontSize--;
                }
            }

            // Generar PDF con el tamaño de fuente calculado
            doc = new jsPDF();
            y = 15;
            // Colores y estilos
            const colorHeader = "#004d40";
            const colorTableHeader = "#e0f7fa";
            const colorTableRow = "#f9f9f9";
            const colorTableTotal = "#b2dfdb";
            const colorClub = "#388e3c";
            const colorBox = "#e3f2fd";

            // Título principal
            doc.setFontSize(fontSize);
            doc.setTextColor(colorHeader);
            doc.setFont("helvetica", "bold");
            doc.text('LIQUIDACIÓN DE GASTOS DE CARACTER INDIVIDUAL POR DESPLAZAMIENTOS', 105, y, { align: 'center' });
            y += 8 * (fontSize / 14);

            // Nombre del club
            doc.setFontSize(fontSize - 1);
            doc.setTextColor(colorClub);
            doc.setFont("helvetica", "bold");
            doc.text(clubName, 105, y, { align: 'center' });
            y += 7 * (fontSize / 13);

            // CIF
            doc.setFontSize(Math.max(fontSize - 3, minFontSize));
            doc.setTextColor(60, 60, 60);
            doc.setFont("helvetica", "normal");
            doc.text(`CIF: ${cif}`, 105, y, { align: 'center' });
            y += 10 * (fontSize / 11);

            // Datos del solicitante en caja
            const infoScale = (fontSize / 11);
            const contactLineHeight = 6 * infoScale;
            const addressLines = doc.splitTextToSize(`Dirección: ${contactData.address || ''}`, 176);
            const emailLines = doc.splitTextToSize(`Correo electrónico: ${contactData.email || ''}`, 176);
            const addressStartY = y + (11 * infoScale);
            const emailStartY = addressStartY + (addressLines.length * contactLineHeight) + (1 * infoScale);
            const kmRowY = emailStartY + (emailLines.length * contactLineHeight);
            const monthRowY = kmRowY + (7 * infoScale);
            const infoBoxHeight = (monthRowY - y) + (6 * infoScale);

            doc.setFillColor(227, 242, 253); // colorBox
            doc.roundedRect(8, y - 2, 194, infoBoxHeight, 3, 3, 'F');
            doc.setFontSize(Math.max(fontSize - 3, minFontSize));
            doc.setTextColor(44, 62, 80);
            doc.setFont("helvetica", "normal");
            doc.text(`Nombre: ${userData.fullName || ''}`, 12, y + 4 * (fontSize / 11));
            doc.text(`DNI: ${userData.dni || ''}`, 100, y + 4 * (fontSize / 11));
            doc.text(addressLines, 12, addressStartY);
            doc.text(emailLines, 12, emailStartY);
            doc.text(`Kilómetros hasta el club: ${residenceKm}`, 12, kmRowY);
            doc.text(`Año: ${year !== undefined ? year : ''}`, 100, kmRowY);
            doc.text(`Mes: ${month !== undefined && month !== '' ? new Date(0, month).toLocaleString('es-ES', { month: 'long' }) : ''}`, 12, monthRowY);
            y += infoBoxHeight + (2 * infoScale);

            // Resumen de Recorridos en caja
            doc.setFillColor(224, 247, 250); // colorTableHeader
            doc.roundedRect(8, y - 2, 194, 15 * (fontSize / 11), 2, 2, 'F');
            doc.setFontSize(Math.max(fontSize - 3, minFontSize));
            doc.setTextColor(44, 62, 80);
            doc.text('Resumen de Recorridos:', 12, y + 3 * (fontSize / 11));
            doc.setFontSize(10);
            doc.text(`Km hasta el club: ${kmClub}`, 12, y + 9);
            doc.text(`Asistencia a entrenamientos y partidos: ${asistencia}`, 70, y + 9);
            doc.text(`Recorrido: ${recorrido.toFixed(2)} km`, 140, y + 9);
            y += 15;
            doc.setFontSize(10);
            doc.setTextColor(33, 150, 243);
            doc.text(`Total gasto en recorrido: ${gastoRecorrido} €`, 140, y + 3);
            y += 10;

            // Tabla de Desplazamientos (mejor visualización)
            doc.setFontSize(12);
            doc.setTextColor(colorHeader);
            doc.setFont("helvetica", "bold");
            doc.text('Tabla de Desplazamientos', 10, y); y += 7;

            // Encabezados tabla
            const tableColumnHeaders = ["Fecha", "Localidad", "Km (ida y vuelta)"];
            const tableRows = matchRows.slice();
            tableRows.push([
                "TOTAL",
                "",
                totalKm.toFixed(2)
            ]);
            tableRows.push([
                "",
                "Importe por km",
                "0,26"
            ]);
            tableRows.push([
                "",
                "Importe total (€)",
                importeKm
            ]);

            // Ajuste de columnas para mejor visualización
            let tableStartY = y;
            let colX = [10, 70, 150]; // Más espacio para localidad y km
            doc.setFontSize(10);
            doc.setTextColor(0, 77, 64);
            doc.setFillColor(224, 247, 250);
            // Encabezados
            doc.rect(colX[0] - 2, tableStartY - 5, 55, 8, 'F');
            doc.rect(colX[1] - 2, tableStartY - 5, 75, 8, 'F');
            doc.rect(colX[2] - 2, tableStartY - 5, 40, 8, 'F');
            tableColumnHeaders.forEach((header, i) => {
                doc.text(header, colX[i], tableStartY);
            });
            let rowY = tableStartY + 6;
            tableRows.forEach((row, idx) => {
                // Alternar color de fondo
                if (idx === tableRows.length - 3) {
                    doc.setFillColor(178, 223, 219); // colorTableTotal
                } else if (idx % 2 === 0) {
                    doc.setFillColor(249, 249, 249);
                } else {
                    doc.setFillColor(224, 247, 250);
                }
                // Celdas
                doc.rect(colX[0] - 2, rowY - 4, 55, 7, 'F');
                doc.rect(colX[1] - 2, rowY - 4, 75, 7, 'F');
                doc.rect(colX[2] - 2, rowY - 4, 40, 7, 'F');
                doc.setTextColor(44, 62, 80);
                doc.text(String(row[0]), colX[0], rowY, { maxWidth: 50 });
                doc.text(String(row[1]), colX[1], rowY, { maxWidth: 70 });
                doc.text(String(row[2]), colX[2], rowY, { maxWidth: 35 });
                rowY += 7;
                if (rowY > 270) { doc.addPage(); rowY = 15; }
            });
            y = rowY + 3;


            // Tabla de gastos de transporte (mejor visualización)
            if (transportRows.length > 0) {
                if (y + 25 > doc.internal.pageSize.getHeight() - 15) {
        doc.addPage();
        y = 15;
    }
                doc.setFontSize(12);
                doc.setTextColor(colorHeader);
                doc.setFont("helvetica", "bold");
                doc.text('Tabla de Gastos de Transporte', 10, y); y += 7;
                // Añadir columna Concepto
                const transportHeaders = ["Fecha", "Concepto", "Importe (€)"];
                doc.setFontSize(10);
                doc.setTextColor(0, 77, 64);
                doc.setFillColor(224, 247, 250);
                // Encabezados
                doc.rect(10 - 2, y - 5, 40, 8, 'F');
                doc.rect(55 - 2, y - 5, 60, 8, 'F');
                doc.rect(120 - 2, y - 5, 40, 8, 'F');
                doc.text(transportHeaders[0], 10, y);
                doc.text(transportHeaders[1], 55, y);
                doc.text(transportHeaders[2], 120, y);
                let tRowY = y + 7;
               (formData.transportExpenses || []).forEach((exp, idx) => {
    tRowY = dibujarFilaGastoPDF(doc, tRowY, exp, idx);
});
                // Fila total gasto transporte
                doc.setFillColor(178, 223, 219);
                doc.rect(10 - 2, tRowY - 4, 110, 7, 'F');
                doc.rect(120 - 2, tRowY - 4, 40, 7, 'F');
                doc.setTextColor(44, 62, 80);
                doc.text("TOTAL GASTO TRANSPORTE", 10, tRowY);
                doc.text(totalGastoTransporte.toFixed(2), 120, tRowY);
                y = tRowY + 10;
            } else {
                y += 5;
            }

            // Tabla de gastos en dietas (igual visual que transporte)
            if (dietRows.length > 0) {
                if (y + 25 > doc.internal.pageSize.getHeight() - 15) {
    doc.addPage();
    y = 15;
}
                doc.setFontSize(12);
                doc.setTextColor(colorHeader);
                doc.setFont("helvetica", "bold");
                doc.text('Tabla de gastos: dietas y material deportivo con justificación', 10, y); y += 7;
                // Añadir columna Concepto
                const dietHeaders = ["Fecha", "Concepto", "Importe (€)"];
                doc.setFontSize(10);
                doc.setTextColor(0, 77, 64);
                doc.setFillColor(224, 247, 250);
                // Encabezados
                doc.rect(10 - 2, y - 5, 40, 8, 'F');
                doc.rect(55 - 2, y - 5, 60, 8, 'F');
                doc.rect(120 - 2, y - 5, 40, 8, 'F');
                doc.text(dietHeaders[0], 10, y);
                doc.text(dietHeaders[1], 55, y);
                doc.text(dietHeaders[2], 120, y);
                let dRowY = y + 7;
                (formData.dietExpenses || []).forEach((exp, idx) => {
    dRowY = dibujarFilaGastoPDF(doc, dRowY, exp, idx);
});
                // Fila total gasto dietas
                doc.setFillColor(178, 223, 219);
                doc.rect(10 - 2, dRowY - 4, 110, 7, 'F');
                doc.rect(120 - 2, dRowY - 4, 40, 7, 'F');
                doc.setTextColor(44, 62, 80);
                doc.text("TOTAL GASTO DIETAS", 10, dRowY);
                doc.text(totalGastoDietas.toFixed(2), 120, dRowY);
                y = dRowY + 10;
            } else {
                y += 5;
            }

            // Añadir gasto por dietas (sin justificación) siempre, aunque no haya gastos con justificación
            if (y + 15 > doc.internal.pageSize.getHeight() - 15) {
    doc.addPage();
    y = 15;
}
            doc.setFillColor(232, 245, 233);
            doc.roundedRect(8, y - 2, 194, 9, 2, 2, 'F');
            doc.setFontSize(11);
            doc.setTextColor(56, 142, 60);
            doc.text(`Gasto por dietas (sin justificación): ${semanas} semanas x ${importeSemanal.toFixed(2)}€ = ${importeDietas} €`, 12, y + 5);
            y += 13;

            // Eliminar los textos debajo de la tabla de gasto en dietas:
            // doc.setFontSize(11);
            // doc.setTextColor(44, 62, 80);
            // doc.text(`Asistencia entrenamientos y partidos: ${formData.trainingAttendance || ''}`, 10, y); y += 7;
            // doc.text(`Gastos en dietas: ${formData.dietExpenses?.length || 0}`, 10, y); y += 7;
            // doc.text(`Semanas en el mes: ${formData.weeksInMonth || ''}`, 10, y); y += 10;

            // Total de gastos antes de la firma
            const alturaPagina = doc.internal.pageSize.getHeight();

if (y + 65 > alturaPagina - 15) {
    doc.addPage();
    y = 15;
}
            doc.setFontSize(13);
            doc.setTextColor(233, 30, 99);
            doc.setFont("helvetica", "bold");
            doc.text(`TOTAL DE GASTOS: ${totalGastos} €`, 10, y); y += 10;

            doc.setFontSize(10);
            doc.setTextColor(44, 62, 80);
            doc.setFont("helvetica", "normal");
            doc.text('Firma del presidente:',10,y); 
            doc.text('Firma del solicitante:', 150, y); y +=20;

            doc.text('________________________',10,y);
            doc.text('________________________',150,y);

            // Añadir nombre completo y DNI del usuario debajo de la firma del solicitante, más juntos

            y += 10;
            const nombreDniOffset = -2;
            let fechaY = y + nombreDniOffset + 6;
            if (userData && userData.fullName) {
                doc.text(userData.fullName, 150, y + nombreDniOffset);
                fechaY = y + nombreDniOffset + 6;
            }
            if (userData && userData.dni) {
                doc.text(userData.dni, 150, y + nombreDniOffset + 6);
                fechaY = y + nombreDniOffset + 12;
            }

            // Mostrar la fecha justo debajo del DNI del solicitante
            doc.text('Fecha: ' + new Date().toLocaleDateString(), 190, fechaY, { align: 'right' });

            // Mostrar nombre y DNI del presidente justo debajo de la línea de firma del presidente
            let yPresidente = y - 2; // y está justo después de la línea de firma
            doc.setFontSize(10);
            doc.setTextColor(44, 62, 80);
            if (president.name) {
                doc.text(president.name, 10, yPresidente);
                yPresidente += 6;
            }
            if (president.dni) {
                doc.text(president.dni, 10, yPresidente);
                yPresidente += 6;
            }

            doc.save(`hoja_${username}_${year}_${month}.pdf`);
            } catch (error) {
                console.error('Error generando PDF:', error);
                alert('Error al generar el PDF');
            }
        });
        
        // Cargar formularios al iniciar
        cargarFormularios();

        // --- Funcionalidad de generación masiva de PDFs ---
        const filterUserSelect = document.getElementById('filter-user');
        const filterYearSelect = document.getElementById('filter-year');
        const filterMonthSelect = document.getElementById('filter-month');
        const generateBatchPdfBtn = document.getElementById('generate-batch-pdf-btn');
        const batchStatus = document.getElementById('batch-status');

        // Poblar filtros cuando se carguen los formularios
        async function poblarFiltros() {
            try {
                const response = await fetch('/api/formularios', {
                    headers: getAuthHeaders()
                });
                const formularios = await response.json();
                
                const clubForms = formularios.filter(f => f.clubCode === getSessionClubCode());
                
                // Obtener usuarios únicos
                const users = new Set();
                const years = new Set();
                
                clubForms.forEach(form => {
                    users.add(form.username);
                    years.add(form.year);
                });
                
                // Poblar select de usuarios
                filterUserSelect.innerHTML = '<option value="all">Todos</option>';
                Array.from(users).sort().forEach(user => {
                    const option = document.createElement('option');
                    option.value = user;
                    option.textContent = user;
                    filterUserSelect.appendChild(option);
                });
                
                // Poblar select de años
                filterYearSelect.innerHTML = '<option value="all">Todos</option>';
                Array.from(years).sort().forEach(year => {
                    const option = document.createElement('option');
                    option.value = year;
                    option.textContent = year;
                    filterYearSelect.appendChild(option);
                });
            } catch (error) {
                console.error('Error poblando filtros:', error);
            }
        }

        // Función auxiliar para generar un PDF individual
        async function generarPDFIndividual(formData, userData) {
            const { jsPDF } = window.jspdf;
            const doc = new jsPDF();
            const president = await getClubPresident(userData.clubCode);
            const residenceAddress = (formData.residenceAddress ?? formData.direccionResidencia ?? userData.address) || '';
            const residenceKmRaw = formData.residenceKm ?? formData.kmResidencia ?? userData.km;
            const residenceKm = residenceKmRaw !== undefined && residenceKmRaw !== null ? String(residenceKmRaw) : '';
            const contactData = splitAddressAndEmail(residenceAddress, userData.email);

            const year = formData.year;
            const month = formData.month;
            const username = formData.username;

            // Obtener nombre del club actual desde la API
            let clubName = "Club no identificado";

            try {
                const clubResponse = await fetch('/api/clubs/me', {
                    headers: getAuthHeaders()
                });

                if (clubResponse.ok) {
                    const club = await clubResponse.json();
                    clubName = club.club_name || userData.clubCode || "Club no identificado";
                } else if (userData.clubCode) {
                    clubName = userData.clubCode;
                }
            } catch (error) {
                console.error('Error al cargar el nombre del club:', error);

                if (userData.clubCode) {
                    clubName = userData.clubCode;
                }
            }
            const cif = userData.clubCode || '';

            // Preparar datos de desplazamientos
            const matches = (formData.matches || []);
            let totalKm = 0;
            const matchRows = matches.map(match => {
                const kmIdaVuelta = (parseFloat(match.km) || 0) * 2;
                totalKm += kmIdaVuelta;
                return [
                    match.date || '',
                    match.locality || '',
                    kmIdaVuelta.toFixed(2)
                ];
            });
            const importeKm = (totalKm * 0.26).toFixed(2);

            // Gasto por dietas
            const semanas = parseInt(formData.weeksInMonth) || 0;
            const valorImporte = formData.importeSemanalAplicado
    ?? formData.importe_semanal_aplicado;

if (
    (typeof valorImporte !== 'number' &&
     typeof valorImporte !== 'string') ||
    !/^\d+(?:\.\d{1,2})?$/.test(String(valorImporte))
) {
    throw new Error('Importe semanal aplicado no válido');
}

const importeSemanal = Number(valorImporte);

if (
    !Number.isFinite(importeSemanal) ||
    importeSemanal < 0 ||
    importeSemanal > 99999999.99
) {
    throw new Error('Importe semanal aplicado fuera de rango');
}

const importeDietas = (semanas * importeSemanal).toFixed(2);

            // Tabla de gastos de transporte
            const transportExpenses = (formData.transportExpenses || []);
            let totalGastoTransporte = 0;
            const transportRows = transportExpenses.map(exp => {
                const amount = parseFloat(exp.amount) || 0;
                totalGastoTransporte += amount;
                return [
                    exp.date || '',
                    amount.toFixed(2)
                ];
            });

            // Preparar datos de gastos en dietas
            const dietExpenses = (formData.dietExpenses || []);
            let totalGastoDietas = 0;
            const dietRows = dietExpenses.map(exp => {
                const amount = parseFloat(exp.amount) || 0;
                totalGastoDietas += amount;
                return [
                    exp.date || '',
                    amount.toFixed(2)
                ];
            });

            // Cálculo de recorrido y gasto en recorrido
            const kmClub = parseFloat(residenceKm) || 0;
            const asistencia = parseInt(formData.trainingAttendance) || 0;
            const recorrido = kmClub * 2 * asistencia;
            const gastoRecorrido = (recorrido * 0.26).toFixed(2);

            // Calcular total de gastos
            const totalGastos = (
                parseFloat(importeKm) +
                parseFloat(gastoRecorrido) +
                parseFloat(totalGastoTransporte) +
                parseFloat(importeDietas) +
                parseFloat(totalGastoDietas)
            ).toFixed(2);

            // Generar PDF tipo contrato con estilo visual mejorado (FORMATO ORIGINAL)
            const colorHeader = "#004d40";
            const colorTableHeader = "#e0f7fa";
            const colorTableRow = "#f9f9f9";
            const colorTableTotal = "#b2dfdb";
            const colorClub = "#388e3c";
            const colorBox = "#e3f2fd";

            let y = 15;
            // Título principal
            doc.setFontSize(14);
            doc.setTextColor(colorHeader);
            doc.setFont("helvetica", "bold");
            doc.text('LIQUIDACIÓN DE GASTOS DE CARACTER INDIVIDUAL POR DESPLAZAMIENTOS', 105, y, { align: 'center' });
            y += 8;

            // Nombre del club
            doc.setFontSize(13);
            doc.setTextColor(colorClub);
            doc.setFont("helvetica", "bold");
            doc.text(clubName, 105, y, { align: 'center' });
            y += 7;

            // CIF
            doc.setFontSize(11);
            doc.setTextColor(60, 60, 60);
            doc.setFont("helvetica", "normal");
            doc.text(`CIF: ${cif}`, 105, y, { align: 'center' });
            y += 10;

            // Datos del solicitante en caja
            const addressLines = doc.splitTextToSize(`Dirección: ${contactData.address || ''}`, 176);
            const emailLines = doc.splitTextToSize(`Correo electrónico: ${contactData.email || ''}`, 176);
            const contactLineHeight = 6;
            const addressStartY = y + 11;
            const emailStartY = addressStartY + (addressLines.length * contactLineHeight) + 1;
            const kmRowY = emailStartY + (emailLines.length * contactLineHeight);
            const monthRowY = kmRowY + 7;
            const infoBoxHeight = (monthRowY - y) + 6;

            doc.setFillColor(227, 242, 253);
            doc.roundedRect(8, y - 2, 194, infoBoxHeight, 3, 3, 'F');
            doc.setFontSize(11);
            doc.setTextColor(44, 62, 80);
            doc.setFont("helvetica", "normal");
            doc.text(`Nombre: ${userData.fullName || ''}`, 12, y + 4);
            doc.text(`DNI: ${userData.dni || ''}`, 100, y + 4);
            doc.text(addressLines, 12, addressStartY);
            doc.text(emailLines, 12, emailStartY);
            doc.text(`Kilómetros hasta el club: ${residenceKm}`, 12, kmRowY);
            doc.text(`Año: ${year !== undefined ? year : ''}`, 100, kmRowY);
            doc.text(`Mes: ${month !== undefined && month !== '' ? new Date(0, month).toLocaleString('es-ES', { month: 'long' }) : ''}`, 12, monthRowY);
            y += infoBoxHeight + 2;

            // Resumen de Recorridos en caja
            doc.setFillColor(224, 247, 250);
            doc.roundedRect(8, y - 2, 194, 15, 2, 2, 'F');
            doc.setFontSize(11);
            doc.setTextColor(44, 62, 80);
            doc.text('Resumen de Recorridos:', 12, y + 3);
            doc.setFontSize(10);
            doc.text(`Km hasta el club: ${kmClub}`, 12, y + 9);
            doc.text(`Asistencia a entrenamientos y partidos: ${asistencia}`, 70, y + 9);
            doc.text(`Recorrido: ${recorrido.toFixed(2)} km`, 140, y + 9);
            y += 15;
            doc.setFontSize(10);
            doc.setTextColor(33, 150, 243);
            doc.text(`Total gasto en recorrido: ${gastoRecorrido} €`, 140, y + 3);
            y += 10;

            // Tabla de Desplazamientos
            doc.setFontSize(12);
            doc.setTextColor(colorHeader);
            doc.setFont("helvetica", "bold");
            doc.text('Tabla de Desplazamientos', 10, y); y += 7;

            // Encabezados tabla
            const tableColumnHeaders = ["Fecha", "Localidad", "Km (ida y vuelta)"];
            const tableRows = matchRows.slice();
            tableRows.push([
                "TOTAL",
                "",
                totalKm.toFixed(2)
            ]);
            tableRows.push([
                "",
                "Importe por km",
                "0,26"
            ]);
            tableRows.push([
                "",
                "Importe total (€)",
                importeKm
            ]);

            let tableStartY = y;
            let colX = [10, 70, 150];
            doc.setFontSize(10);
            doc.setTextColor(0, 77, 64);
            doc.setFillColor(224, 247, 250);
            doc.rect(colX[0] - 2, tableStartY - 5, 55, 8, 'F');
            doc.rect(colX[1] - 2, tableStartY - 5, 75, 8, 'F');
            doc.rect(colX[2] - 2, tableStartY - 5, 40, 8, 'F');
            tableColumnHeaders.forEach((header, i) => {
                doc.text(header, colX[i], tableStartY);
            });
            let rowY = tableStartY + 6;
            tableRows.forEach((row, idx) => {
                if (idx === tableRows.length - 3) {
                    doc.setFillColor(178, 223, 219);
                } else if (idx % 2 === 0) {
                    doc.setFillColor(249, 249, 249);
                } else {
                    doc.setFillColor(224, 247, 250);
                }
                doc.rect(colX[0] - 2, rowY - 4, 55, 7, 'F');
                doc.rect(colX[1] - 2, rowY - 4, 75, 7, 'F');
                doc.rect(colX[2] - 2, rowY - 4, 40, 7, 'F');
                doc.setTextColor(44, 62, 80);
                doc.text(String(row[0]), colX[0], rowY, { maxWidth: 50 });
                doc.text(String(row[1]), colX[1], rowY, { maxWidth: 70 });
                doc.text(String(row[2]), colX[2], rowY, { maxWidth: 35 });
                rowY += 7;
                if (rowY > 270) { doc.addPage(); rowY = 15; }
            });
            y = rowY + 3;

            // Gasto por dietas en caja
            if (y + 15 > doc.internal.pageSize.getHeight() - 15) {
    doc.addPage();
    y = 15;
}
            doc.setFillColor(232, 245, 233);
            doc.roundedRect(8, y - 2, 194, 9, 2, 2, 'F');
            doc.setFontSize(11);
            doc.setTextColor(56, 142, 60);
            doc.text(`Gasto por dietas (sin justificación): ${semanas} semanas x ${importeSemanal.toFixed(2)}€ = ${importeDietas} €`, 12, y + 5);
            y += 13;

            // Tabla de gastos de transporte
            if (transportRows.length > 0) {
                if (y + 25 > doc.internal.pageSize.getHeight() - 15) {
        doc.addPage();
        y = 15;
    }
                doc.setFontSize(12);
                doc.setTextColor(colorHeader);
                doc.setFont("helvetica", "bold");
                doc.text('Tabla de Gastos de Transporte', 10, y); y += 7;
                const transportHeaders = ["Fecha", "Concepto", "Importe (€)"];
                doc.setFontSize(10);
                doc.setTextColor(0, 77, 64);
                doc.setFillColor(224, 247, 250);
                doc.rect(10 - 2, y - 5, 40, 8, 'F');
                doc.rect(55 - 2, y - 5, 60, 8, 'F');
                doc.rect(120 - 2, y - 5, 40, 8, 'F');
                doc.text(transportHeaders[0], 10, y);
                doc.text(transportHeaders[1], 55, y);
                doc.text(transportHeaders[2], 120, y);
                let tRowY = y + 7;
                (formData.transportExpenses || []).forEach((exp, idx) => {
    tRowY = dibujarFilaGastoPDF(doc, tRowY, exp, idx);
});
                doc.setFillColor(178, 223, 219);
                doc.rect(10 - 2, tRowY - 4, 110, 7, 'F');
                doc.rect(120 - 2, tRowY - 4, 40, 7, 'F');
                doc.setTextColor(44, 62, 80);
                doc.text("TOTAL GASTO TRANSPORTE", 10, tRowY);
                doc.text(totalGastoTransporte.toFixed(2), 120, tRowY);
                y = tRowY + 10;
            } else {
                y += 5;
            }

            // Tabla de gastos en dietas
            if (dietRows.length > 0) {
                if (y + 25 > doc.internal.pageSize.getHeight() - 15) {
    doc.addPage();
    y = 15;
}
                doc.setFontSize(12);
                doc.setTextColor(colorHeader);
                doc.setFont("helvetica", "bold");
                doc.text('Tabla de Gastos en Dietas', 10, y); y += 7;
                const dietHeaders = ["Fecha", "Concepto", "Importe (€)"];
                doc.setFontSize(10);
                doc.setTextColor(0, 77, 64);
                doc.setFillColor(224, 247, 250);
                doc.rect(10 - 2, y - 5, 40, 8, 'F');
                doc.rect(55 - 2, y - 5, 60, 8, 'F');
                doc.rect(120 - 2, y - 5, 40, 8, 'F');
                doc.text(dietHeaders[0], 10, y);
                doc.text(dietHeaders[1], 55, y);
                doc.text(dietHeaders[2], 120, y);
                let dRowY = y + 7;
                (formData.dietExpenses || []).forEach((exp, idx) => {
    dRowY = dibujarFilaGastoPDF(doc, dRowY, exp, idx);
});
                doc.setFillColor(178, 223, 219);
                doc.rect(10 - 2, dRowY - 4, 110, 7, 'F');
                doc.rect(120 - 2, dRowY - 4, 40, 7, 'F');
                doc.setTextColor(44, 62, 80);
                doc.text("TOTAL GASTO DIETAS", 10, dRowY);
                doc.text(totalGastoDietas.toFixed(2), 120, dRowY);
                y = dRowY + 10;
            } else {
                y += 5;
            }

            // Total de gastos antes de la firma
            const alturaPagina = doc.internal.pageSize.getHeight();

if (y + 65 > alturaPagina - 15) {
    doc.addPage();
    y = 15;
}
            doc.setFontSize(13);
            doc.setTextColor(233, 30, 99);
            doc.setFont("helvetica", "bold");
            doc.text(`TOTAL DE GASTOS: ${totalGastos} €`, 10, y); y += 20;

            doc.setFontSize(10);
            doc.setTextColor(44, 62, 80);
            doc.setFont("helvetica", "normal");
            doc.text('Firma del presidente:',10,y); 
            doc.text('Firma del solicitante:', 150, y); y += 12;
            const signatureLineY = y + 8;
            doc.text('________________________', 10, signatureLineY);
            doc.text('________________________', 150, signatureLineY);
            doc.text(president.name || '', 10, signatureLineY + 6);
            doc.text(president.dni || '', 10, signatureLineY + 12);
            doc.text(userData.fullName || '', 150, signatureLineY + 6);
            doc.text(userData.dni || '', 150, signatureLineY + 12);
            doc.text('Fecha: ' + new Date().toLocaleDateString(), 170, signatureLineY + 18);

            return doc;
        }

        // Generar PDFs en lote
        generateBatchPdfBtn.addEventListener('click', async function() {
            const selectedUser = filterUserSelect.value;
            const selectedYear = filterYearSelect.value;
            const selectedMonth = filterMonthSelect.value;
            // Mostrar que se está trabajando
generateBatchPdfBtn.disabled = true;
generateBatchPdfBtn.textContent = '⏳ Generando PDFs...';

            batchStatus.textContent = 'Generando PDFs...';
            batchStatus.className = 'batch-status info';

            try {
                const response = await fetch('/api/formularios', {
                    headers: getAuthHeaders()
                });
                const formularios = await response.json();
                
                // Filtrar formularios según selección
                let filteredForms = formularios.filter(f => f.clubCode === getSessionClubCode());
                
                if (selectedUser !== 'all') {
                    filteredForms = filteredForms.filter(f => f.username === selectedUser);
                }
                if (selectedYear !== 'all') {
                    filteredForms = filteredForms.filter(f => f.year.toString() === selectedYear);
                }
                if (selectedMonth !== 'all') {
                    filteredForms = filteredForms.filter(f => f.month.toString() === selectedMonth);
                }

                if (filteredForms.length === 0) {
                    batchStatus.textContent = 'No se encontraron formularios con los filtros seleccionados.';
                    batchStatus.className = 'batch-status error';
                    return;
                }

                // Crear un ZIP para guardar todos los PDFs
const zip = new JSZip();

// Contador de PDFs generados
let count = 0;
                for (const formData of filteredForms) {
                    try {
                        // Obtener datos del usuario
                        const userResponse = await fetch(`/api/users/${formData.username}`, {
                            headers: getAuthHeaders()
                        });
                        const userData = userResponse.ok ? await userResponse.json() : {};
                        
                        // Generar PDF
                        const doc = await generarPDFIndividual(formData, userData);
                        const nombrePDF = `hoja_${formData.username}_${formData.year}_${formData.month}.pdf`;

const pdfBlob = doc.output('blob');

zip.file(nombrePDF, pdfBlob);
                        
                        count++;

// Actualizar progreso en el botón
generateBatchPdfBtn.textContent =
    `⏳ Generando PDFs... ${count} de ${filteredForms.length}`;

// Actualizar mensaje de estado
batchStatus.textContent =
    `Generando PDFs... ${count}/${filteredForms.length}`;

// Permitir que el navegador actualice visualmente el botón
                await new Promise(resolve => setTimeout(resolve, 0));
                        
                    } catch (error) {
                        console.error('Error generando PDF para:', formData.username, error);
                    }
                }

                if (count === 0) {
    batchStatus.textContent = 'No se pudo generar ningún PDF.';
    batchStatus.className = 'batch-status error';
    return;
}

// Generar el archivo ZIP
batchStatus.textContent = 'Comprimiendo PDFs...';
generateBatchPdfBtn.textContent = '📦 Comprimiendo ZIP...';

const zipBlob = await zip.generateAsync({
    type: 'blob',
    compression: 'DEFLATE',
    compressionOptions: { level: 6 }
});

// Crear nombre según los filtros
const nombreZIP = `Hojas_${selectedYear === 'all' ? 'Todos' : selectedYear}_${selectedMonth === 'all' ? 'Todos' : Number(selectedMonth) + 1}_${selectedUser === 'all' ? 'Todos' : selectedUser}.zip`;

// Descargar el ZIP
const url = URL.createObjectURL(zipBlob);
const link = document.createElement('a');

link.href = url;
link.download = nombreZIP;

document.body.appendChild(link);
link.click();
link.remove();

setTimeout(() => URL.revokeObjectURL(url), 1000);

batchStatus.textContent = `✓ Se generaron ${count} PDFs en un único ZIP.`;
batchStatus.className = 'batch-status success';
            } catch (error) {
    console.error('Error en generación masiva:', error);
    batchStatus.textContent = 'Error al generar los PDFs.';
    batchStatus.className = 'batch-status error';
} finally {
    // Restaurar el botón tanto si termina bien como si hay un error
    generateBatchPdfBtn.disabled = false;
    generateBatchPdfBtn.textContent = '🎯 Generar PDFs Seleccionados';
}
        });

        // Poblar filtros al cargar la página
        poblarFiltros();
