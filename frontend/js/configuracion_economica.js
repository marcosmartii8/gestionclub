
"use strict";

(() => {
    const API_URL = "/api/configuracion-economica/masiva";

    const MONTHS = [
        "Enero", "Febrero", "Marzo", "Abril",
        "Mayo", "Junio", "Julio", "Agosto",
        "Septiembre", "Octubre", "Noviembre", "Diciembre"
    ];

    const $ = id => document.getElementById(id);

    const elements = {
        volver: $("volver-button"),
        year: $("year-select"),
        month: $("month-select"),
        consultar: $("consultar-button"),

        loading: $("loading-message"),
        loadingText: $("loading-text"),
        error: $("error-message"),
        success: $("success-message"),

        count: $("volunteer-count"),
        selectedCount: $("selected-count"),
        table: $("volunteers-table-body"),
        search: $("volunteer-search"),
        selectAll: $("select-all-volunteers"),
        clearSelection: $("clear-selection-button"),
        configureSelected: $("configure-selected-button"),

        editCard: $("edit-card"),
        selectedName: $("selected-volunteer-name"),
        selectedList: $("selected-volunteers-list"),
        amount: $("importe-semanal"),

        yearStart: $("year-start"),
        monthStart: $("month-start"),
        yearEnd: $("year-end"),
        monthEnd: $("month-end"),
        endPeriodGroup: $("end-period-group"),
        indefinite: $("periodo-indefinido"),

        updateConfiguration: $("actualizar-configuracion"),
        updatePending: $("actualizar-pendientes"),
        updateCompleted: $("actualizar-completados"),
        completedWarning: $("completed-warning"),

        cancel: $("cancelar-button"),
        previewButton: $("preview-button"),

        previewCard: $("preview-card"),
        previewPeriod: $("preview-period"),
        previewAmount: $("preview-amount"),
        previewVolunteers: $("preview-volunteers"),
        previewPending: $("preview-pending"),
        previewCompleted: $("preview-completed"),
        previewNotCreated: $("preview-not-created"),
        previewConfigurations: $("preview-configurations"),
        previewTotal: $("preview-total"),
        previewTable: $("preview-table-body"),

        configurationChanges: $("configuration-changes"),
        configurationChangesList: $("configuration-changes-list"),
        previewExpired: $("preview-expired"),
        editPreview: $("edit-preview-button"),
        continueConfirmation: $("continue-confirmation-button"),

        confirmationCard: $("confirmation-card"),
        confirmationSummary: $("confirmation-summary"),
        confirmationCompletedContainer:
            $("confirmation-completed-container"),
        confirmCompleted: $("confirmar-completados"),
        cancelConfirmation: $("cancel-confirmation-button"),
        save: $("guardar-button"),

        resultCard: $("result-card"),
        resultVolunteers: $("result-volunteers"),
        resultPending: $("result-pending"),
        resultCompleted: $("result-completed"),
        resultTotal: $("result-total"),
        resultTable: $("result-table-body"),
        operationId: $("operation-id"),
        newOperation: $("new-operation-button")
    };

    let volunteers = [];
    let selectedUsernames = new Set();

    let previewData = null;
    let previewPayload = null;

    let busy = false;
    let consultedPeriod = null;

    // ==========================================
    // AUTENTICACIÓN Y COMUNICACIÓN CON EL BACKEND
    // ==========================================

    function getHeaders(json = false) {
        if (
            !window.AuthUtils ||
            typeof window.AuthUtils.getAuthHeaders !== "function"
        ) {
            throw new Error(
                "No se ha podido cargar el sistema de autenticación."
            );
        }

        return {
            ...window.AuthUtils.getAuthHeaders(),
            ...(json ? {
                "Content-Type": "application/json"
            } : {})
        };
    }

    async function request(url, options = {}) {
        const response = await fetch(url, {
            ...options,
            headers: getHeaders(!!options.body),
            cache: "no-store"
        });

        let data;

        try {
            data = await response.json();
        } catch {
            const error = new Error(
                "El servidor ha devuelto una respuesta no válida."
            );

            error.status = response.status;

            throw error;
        }

        if (!response.ok) {
            const error = new Error(
                data.message ||
                `Error del servidor (${response.status}).`
            );

            error.status = response.status;

            throw error;
        }

        return data;
    }

    // ==========================================
    // MENSAJES
    // ==========================================

    function showError(message) {
        elements.error.textContent = message;
        elements.error.hidden = false;
        elements.success.hidden = true;

        scrollToElement(elements.error);
    }

    function showSuccess(message) {
        elements.success.textContent = message;
        elements.success.hidden = false;
        elements.error.hidden = true;
    }

    function clearMessages() {
        elements.error.hidden = true;
        elements.success.hidden = true;
    }

    function scrollToElement(element) {
        if (!element || element.hidden) return;

        const reducedMotion = window.matchMedia(
            "(prefers-reduced-motion: reduce)"
        ).matches;

        element.scrollIntoView({
            behavior: reducedMotion ? "auto" : "smooth",
            block: "start"
        });
    }

    // ==========================================
    // FUNCIONES AUXILIARES
    // ==========================================

    function formatAmount(value) {
        if (
            value === null ||
            value === undefined ||
            value === ""
        ) {
            return "—";
        }

        const amount = Number(value);

        if (!Number.isFinite(amount)) {
            return "—";
        }

        return amount.toLocaleString("es-ES", {
            minimumFractionDigits: 2,
            maximumFractionDigits: 2
        }) + " €";
    }

    function formatCount(value) {
        if (value === null || value === undefined) {
            return "No determinado";
        }

        return String(value);
    }

    function formatPeriod(year, month) {
        return `${MONTHS[month]} ${year}`;
    }

    function formatInterval(payload) {
        const start = formatPeriod(
            payload.year_inicio,
            payload.month_inicio
        );

        if (payload.year_fin === null) {
            return `Desde ${start}, indefinidamente`;
        }

        const end = formatPeriod(
            payload.year_fin,
            payload.month_fin
        );

        return `${start} — ${end}`;
    }

    function normalizeText(value) {
        return String(value || "")
            .normalize("NFD")
            .replace(/[\u0300-\u036f]/g, "")
            .toLowerCase()
            .trim();
    }

    function appendCell(row, value, className = "") {
        const cell = document.createElement("td");

        cell.textContent = String(value ?? "—");

        if (className) {
            cell.className = className;
        }

        row.appendChild(cell);

        return cell;
    }

    function renderEmptyRow(table, columns, message) {
        table.replaceChildren();

        const row = document.createElement("tr");
        const cell = document.createElement("td");

        cell.colSpan = columns;
        cell.className = "empty-state";
        cell.textContent = message;

        row.appendChild(cell);
        table.appendChild(row);
    }

    function getSelectedVolunteers() {
        return volunteers.filter(volunteer =>
            selectedUsernames.has(volunteer.username)
        );
    }

    // ==========================================
    // SELECTORES DE FECHA
    // ==========================================

    function populateYears(select) {
        select.replaceChildren();

        for (let year = 2000; year <= 2100; year++) {
            const option = document.createElement("option");

            option.value = String(year);
            option.textContent = String(year);

            select.appendChild(option);
        }
    }

    function populateMonths(select) {
        select.replaceChildren();

        MONTHS.forEach((month, index) => {
            const option = document.createElement("option");

            option.value = String(index);
            option.textContent = month;

            select.appendChild(option);
        });
    }

    function initializeSelectors() {
        [
            elements.year,
            elements.yearStart,
            elements.yearEnd
        ].forEach(populateYears);

        [
            elements.month,
            elements.monthStart,
            elements.monthEnd
        ].forEach(populateMonths);

        const now = new Date();

        elements.year.value = String(now.getFullYear());
        elements.month.value = String(now.getMonth());

        resetApplicationPeriod();
    }

    function resetApplicationPeriod() {
        elements.yearStart.value = elements.year.value;
        elements.monthStart.value = elements.month.value;

        elements.yearEnd.value = elements.year.value;
        elements.monthEnd.value = elements.month.value;

        elements.indefinite.checked = false;

        updateEndPeriod();
    }

    function updateEndPeriod() {
        const indefinite = elements.indefinite.checked;

        elements.endPeriodGroup.hidden = indefinite;

        elements.yearEnd.disabled = busy || indefinite;
        elements.monthEnd.disabled = busy || indefinite;
    }

    // ==========================================
    // CONTROL DE ESTADOS
    // ==========================================

    function setBusy(value, message = "Cargando información...") {
        busy = value;

        elements.loading.hidden = !value;
        elements.loadingText.textContent = message;

        const controls = [
            elements.year,
            elements.month,
            elements.consultar,
            elements.search,
            elements.selectAll,
            elements.clearSelection,
            elements.configureSelected,
            elements.amount,
            elements.yearStart,
            elements.monthStart,
            elements.yearEnd,
            elements.monthEnd,
            elements.indefinite,
            elements.updateConfiguration,
            elements.updatePending,
            elements.updateCompleted,
            elements.cancel,
            elements.previewButton,
            elements.editPreview,
            elements.continueConfirmation,
            elements.confirmCompleted,
            elements.cancelConfirmation,
            elements.save,
            elements.newOperation
        ];

        controls.forEach(control => {
            control.disabled = value;
        });

        elements.table
            .querySelectorAll("input[type='checkbox']")
            .forEach(checkbox => {
                checkbox.disabled = value;
            });

        updateEndPeriod();
        updateSelectionControls();
        updateConfirmationButton();
    }

    function invalidatePreview(showWarning = false) {
        previewData = null;
        previewPayload = null;

        elements.confirmCompleted.checked = false;
        elements.confirmationCard.hidden = true;

        elements.continueConfirmation.disabled = true;
        elements.save.disabled = true;

        elements.previewExpired.hidden = !showWarning;

        if (!showWarning) {
            elements.previewCard.hidden = true;
        }
    }

    function resetEditor() {
        invalidatePreview();

        elements.editCard.hidden = true;
        elements.amount.value = "";

        elements.updateConfiguration.checked = true;
        elements.updatePending.checked = false;
        elements.updateCompleted.checked = false;

        elements.completedWarning.hidden = true;

        resetApplicationPeriod();
    }

    function resetResult() {
        elements.resultCard.hidden = true;
        elements.resultTable.replaceChildren();
        elements.operationId.textContent = "—";
    }

    function onConfigurationChanged() {
        if (busy) return;

        invalidatePreview();
        resetResult();
        clearMessages();

        elements.completedWarning.hidden =
            !elements.updateCompleted.checked;

        updateEndPeriod();
    }

    // ==========================================
    // SELECCIÓN DE VOLUNTARIOS
    // ==========================================

    function getFilteredVolunteers() {
        const search = normalizeText(elements.search.value);

        return [...volunteers]
            .filter(volunteer => {
                if (!search) return true;

                return (
                    normalizeText(volunteer.full_name).includes(search) ||
                    normalizeText(volunteer.username).includes(search)
                );
            })
            .sort((a, b) =>
                String(a.full_name || a.username).localeCompare(
                    String(b.full_name || b.username),
                    "es"
                )
            );
    }

    function updateSelectionControls() {
        const total = volunteers.length;
        const selected = selectedUsernames.size;

        elements.count.textContent =
            `${total} voluntario${total !== 1 ? "s" : ""}`;

        elements.selectedCount.textContent =
            `${selected} seleccionado${selected !== 1 ? "s" : ""}`;

        elements.selectAll.checked =
            total > 0 && selected === total;

        elements.selectAll.indeterminate =
            selected > 0 && selected < total;

        elements.selectAll.disabled =
            busy || total === 0;

        elements.clearSelection.disabled =
            busy || selected === 0;

        elements.configureSelected.disabled =
            busy || selected === 0 || !consultedPeriod;

        elements.previewButton.disabled =
            busy || selected === 0 || !consultedPeriod;

        elements.continueConfirmation.disabled =
            busy || !previewData || !previewPayload;
    }

    function updateSelectedSummary() {
        const selected = getSelectedVolunteers();

        elements.selectedName.textContent =
            `${selected.length} voluntario${selected.length !== 1 ? "s" : ""}`;

        elements.selectedList.replaceChildren();

        selected.forEach(volunteer => {
            const chip = document.createElement("span");

            chip.className = "volunteer-chip";

            chip.textContent =
                volunteer.full_name || volunteer.username;

            elements.selectedList.appendChild(chip);
        });
    }

    function selectionChanged() {
        invalidatePreview();
        resetResult();
        clearMessages();

        if (selectedUsernames.size === 0) {
            resetEditor();
        } else {
            updateSelectedSummary();
        }

        renderVolunteers();
    }

    function toggleVolunteer(username, checked) {
        if (busy) return;

        if (!volunteers.some(v => v.username === username)) {
            return;
        }

        if (checked) {
            selectedUsernames.add(username);
        } else {
            selectedUsernames.delete(username);
        }

        selectionChanged();
    }

    function selectAllVolunteers(checked) {
        if (busy) return;

        selectedUsernames = checked
            ? new Set(volunteers.map(v => v.username))
            : new Set();

        selectionChanged();
    }

    function clearSelection() {
        if (busy) return;

        selectedUsernames.clear();

        resetEditor();
        selectionChanged();
    }

    // ==========================================
    // TABLA DE VOLUNTARIOS
    // ==========================================

    function renderVolunteers() {
        elements.table.replaceChildren();

        const filtered = getFilteredVolunteers();

        updateSelectionControls();

        if (filtered.length === 0) {
            renderEmptyRow(
                elements.table,
                4,
                volunteers.length === 0
                    ? "No hay voluntarios disponibles."
                    : "No se han encontrado voluntarios con esa búsqueda."
            );

            return;
        }

        filtered.forEach(volunteer => {
            const row = document.createElement("tr");

            const selected =
                selectedUsernames.has(volunteer.username);

            row.classList.toggle("selected-row", selected);

            const checkboxCell = document.createElement("td");
            checkboxCell.className = "checkbox-column";

            const checkbox = document.createElement("input");

            checkbox.type = "checkbox";
            checkbox.checked = selected;
            checkbox.disabled = busy;

            checkbox.setAttribute(
                "aria-label",
                `Seleccionar ${volunteer.full_name || volunteer.username}`
            );

            checkbox.addEventListener("change", () => {
                toggleVolunteer(
                    volunteer.username,
                    checkbox.checked
                );
            });

            checkboxCell.appendChild(checkbox);
            row.appendChild(checkboxCell);

            appendCell(
                row,
                volunteer.full_name || volunteer.username
            );

            appendCell(row, volunteer.username);

            appendCell(
                row,
                formatAmount(volunteer.importe_semanal),
                "amount-column"
            );

            elements.table.appendChild(row);
        });
    }

    // ==========================================
    // CONSULTAR CONFIGURACIÓN ECONÓMICA
    // ==========================================

    async function loadConfiguration({
        preserveResult = false,
        preserveMessages = false
    } = {}) {
        if (busy) return false;

        if (!preserveMessages) {
            clearMessages();
        }

        if (!preserveResult) {
            resetResult();
        }

        selectedUsernames.clear();
        volunteers = [];
        consultedPeriod = null;

        elements.search.value = "";

        resetEditor();

        setBusy(true, "Consultando importes semanales...");

        renderVolunteers();

        try {
            const year = Number(elements.year.value);
            const month = Number(elements.month.value);

            const params = new URLSearchParams({
                year: String(year),
                month: String(month)
            });

            const data = await request(
                `${API_URL}?${params.toString()}`
            );

            if (
                data.success !== true ||
                !Array.isArray(data.voluntarios)
            ) {
                throw new Error(
                    "La respuesta de configuración no es válida."
                );
            }

            const usernames = new Set();

            for (const volunteer of data.voluntarios) {
                if (
                    !volunteer ||
                    typeof volunteer.username !== "string" ||
                    !volunteer.username.trim() ||
                    usernames.has(volunteer.username)
                ) {
                    throw new Error(
                        "La lista de voluntarios recibida no es válida."
                    );
                }

                usernames.add(volunteer.username);
            }

            volunteers = data.voluntarios;

            consultedPeriod = { year, month };

            renderVolunteers();

            return true;

        } catch (error) {
            volunteers = [];
            consultedPeriod = null;

            renderVolunteers();

            showError(
                error.message ||
                "No se pudieron consultar los importes."
            );

            return false;

        } finally {
            setBusy(false);
        }
    }

    function consultationPeriodChanged() {
        if (busy) return;

        consultedPeriod = null;
        volunteers = [];
        selectedUsernames.clear();

        resetEditor();
        resetResult();
        clearMessages();

        renderVolunteers();

        renderEmptyRow(
            elements.table,
            4,
            "Pulsa Consultar importes para cargar el periodo seleccionado."
        );
    }

    // ==========================================
    // EDITOR DE CONFIGURACIÓN
    // ==========================================

    function openEditor() {
        if (
            busy ||
            selectedUsernames.size === 0 ||
            !consultedPeriod
        ) {
            return;
        }

        clearMessages();
        resetResult();
        resetEditor();

        updateSelectedSummary();

        const selected = getSelectedVolunteers();

        if (selected.length === 1) {
            const raw = selected[0].importe_semanal;
            const amount = Number(raw);

            if (
                raw !== null &&
                raw !== undefined &&
                raw !== "" &&
                Number.isFinite(amount)
            ) {
                elements.amount.value = amount.toFixed(2);
            }
        }

        elements.editCard.hidden = false;

        updateSelectionControls();

        scrollToElement(elements.editCard);
    }

    function validateAmount() {
        const raw = elements.amount.value.trim();

        if (!raw) {
            throw new Error(
                "Introduce un importe semanal."
            );
        }

        if (!/^\d+(?:\.\d{1,2})?$/.test(raw)) {
            throw new Error(
                "Introduce un importe válido con un máximo de dos decimales."
            );
        }

        const amount = Number(raw);

        if (
            !Number.isFinite(amount) ||
            amount < 0 ||
            amount > 99999999.99
        ) {
            throw new Error(
                "El importe debe estar entre 0 y 99.999.999,99 €."
            );
        }

        return amount;
    }

    function validPeriod(year, month) {
        return (
            Number.isInteger(year) &&
            year >= 2000 &&
            year <= 2100 &&
            Number.isInteger(month) &&
            month >= 0 &&
            month <= 11
        );
    }

    function buildPayload() {
        if (
            !consultedPeriod ||
            selectedUsernames.size === 0
        ) {
            throw new Error(
                "Selecciona al menos un voluntario."
            );
        }

        const usernames = [...selectedUsernames].sort();

        const yearStart = Number(elements.yearStart.value);
        const monthStart = Number(elements.monthStart.value);

        const indefinite = elements.indefinite.checked;

        const yearEnd = indefinite
            ? null
            : Number(elements.yearEnd.value);

        const monthEnd = indefinite
            ? null
            : Number(elements.monthEnd.value);

        if (!validPeriod(yearStart, monthStart)) {
            throw new Error(
                "El periodo inicial no es válido."
            );
        }

        if (!indefinite) {
            if (!validPeriod(yearEnd, monthEnd)) {
                throw new Error(
                    "El periodo final no es válido."
                );
            }

            if (
                yearEnd * 12 + monthEnd <
                yearStart * 12 + monthStart
            ) {
                throw new Error(
                    "El periodo final no puede ser anterior al inicial."
                );
            }

            if (yearEnd === 2100 && monthEnd === 11) {
                throw new Error(
                    "Diciembre de 2100 no puede utilizarse como periodo final."
                );
            }
        }

        const updateConfiguration =
            elements.updateConfiguration.checked;

        const updatePending =
            elements.updatePending.checked;

        const updateCompleted =
            elements.updateCompleted.checked;

        if (
            !updateConfiguration &&
            !updatePending &&
            !updateCompleted
        ) {
            throw new Error(
                "Selecciona al menos una opción de actualización."
            );
        }

        return {
            usernames,
            year_inicio: yearStart,
            month_inicio: monthStart,
            year_fin: yearEnd,
            month_fin: monthEnd,
            importe_semanal: validateAmount(),
            actualizar_pendientes: updatePending,
            actualizar_completados: updateCompleted,
            actualizar_configuracion: updateConfiguration
        };
    }

    // ==========================================
    // VALIDACIÓN DE LA VISTA PREVIA
    // ==========================================

    function isCount(value) {
        return Number.isInteger(value) && value >= 0;
    }

    function matchesSelectedUsers(results, payload) {
        if (
            !Array.isArray(results) ||
            results.length !== payload.usernames.length
        ) {
            return false;
        }

        const expected = new Set(payload.usernames);
        const received = new Set();

        for (const result of results) {
            if (
                !result ||
                !expected.has(result.username) ||
                received.has(result.username)
            ) {
                return false;
            }

            received.add(result.username);
        }

        return received.size === expected.size;
    }

    function validatePreviewResponse(data, payload) {
        if (
            data.success !== true ||
            data.vista_previa !== true ||
            typeof data.huella !== "string" ||
            !/^[0-9a-f]{64}$/.test(data.huella) ||
            data.voluntarios_seleccionados !==
                payload.usernames.length ||
            !matchesSelectedUsers(data.resultados, payload) ||
            data.year_inicio !== payload.year_inicio ||
            data.month_inicio !== payload.month_inicio ||
            data.year_fin !== payload.year_fin ||
            data.month_fin !== payload.month_fin ||
            Number(data.importe_semanal) !== payload.importe_semanal ||
            data.actualizar_configuracion !==
                payload.actualizar_configuracion ||
            !isCount(data.pendientes_afectados) ||
            !isCount(data.completados_afectados) ||
            !isCount(data.formularios_afectados) ||
            !isCount(data.configuraciones_posteriores_sustituidas) ||
            (
                data.sin_realizar !== null &&
                !isCount(data.sin_realizar)
            ) ||
            data.formularios_afectados !==
                data.pendientes_afectados +
                data.completados_afectados
        ) {
            throw new Error(
                "La respuesta de la vista previa no es válida."
            );
        }

        let pending = 0;
        let completed = 0;
        let configurations = 0;

        for (const result of data.resultados) {
            if (
                !isCount(result.pendientes_afectados) ||
                !isCount(result.completados_afectados) ||
                (
                    result.sin_realizar !== null &&
                    !isCount(result.sin_realizar)
                ) ||
                !Array.isArray(
                    result.configuraciones_posteriores_sustituidas
                )
            ) {
                throw new Error(
                    "El detalle de la vista previa no es válido."
                );
            }

            pending += result.pendientes_afectados;
            completed += result.completados_afectados;

            configurations +=
                result.configuraciones_posteriores_sustituidas.length;
        }

        if (
            pending !== data.pendientes_afectados ||
            completed !== data.completados_afectados ||
            configurations !==
                data.configuraciones_posteriores_sustituidas
        ) {
            throw new Error(
                "Los totales de la vista previa no coinciden."
            );
        }
    }

    // ==========================================
    // MOSTRAR VISTA PREVIA
    // ==========================================

    function renderPreview(data, payload) {
        elements.previewPeriod.textContent =
            formatInterval(payload);

        elements.previewAmount.textContent =
            formatAmount(data.importe_semanal);

        elements.previewVolunteers.textContent =
            formatCount(data.voluntarios_seleccionados);

        elements.previewPending.textContent =
            formatCount(data.pendientes_afectados);

        elements.previewCompleted.textContent =
            formatCount(data.completados_afectados);

        elements.previewNotCreated.textContent =
            formatCount(data.sin_realizar);

        elements.previewConfigurations.textContent =
            formatCount(
                data.configuraciones_posteriores_sustituidas
            );

        elements.previewTotal.textContent =
            formatCount(data.formularios_afectados);

        elements.previewTable.replaceChildren();
        elements.configurationChangesList.replaceChildren();

        const sorted = [...data.resultados].sort((a, b) =>
            String(a.full_name || a.username).localeCompare(
                String(b.full_name || b.username),
                "es"
            )
        );

        sorted.forEach(result => {
            const row = document.createElement("tr");

            appendCell(
                row,
                result.full_name || result.username
            );

            appendCell(
                row,
                formatAmount(result.importe_anterior),
                "previous-amount"
            );

            appendCell(
                row,
                formatAmount(result.importe_nuevo),
                "new-amount"
            );

            appendCell(
                row,
                formatCount(result.pendientes_afectados)
            );

            appendCell(
                row,
                formatCount(result.completados_afectados)
            );

            appendCell(
                row,
                formatCount(result.sin_realizar)
            );

            const configurations =
                result.configuraciones_posteriores_sustituidas;

            appendCell(row, configurations.length);

            elements.previewTable.appendChild(row);

            configurations.forEach(configuration => {
                const item = document.createElement("li");

                item.textContent =
                    `${result.full_name || result.username}: ` +
                    `${formatPeriod(
                        configuration.year,
                        configuration.month
                    )} — ` +
                    `${formatAmount(
                        configuration.importe_anterior
                    )} → ` +
                    `${formatAmount(payload.importe_semanal)}`;

                elements.configurationChangesList.appendChild(item);
            });
        });

        elements.configurationChanges.hidden =
            data.configuraciones_posteriores_sustituidas === 0;

        elements.previewExpired.hidden = true;
        elements.previewCard.hidden = false;

        elements.confirmationCard.hidden = true;
        elements.continueConfirmation.disabled = busy;

        scrollToElement(elements.previewCard);
    }

    // ==========================================
    // GENERAR VISTA PREVIA
    // ==========================================

    async function generatePreview() {
        if (busy || elements.editCard.hidden) return;

        clearMessages();
        invalidatePreview();
        resetResult();

        let payload;

        try {
            payload = buildPayload();

        } catch (error) {
            showError(error.message);
            return;
        }

        setBusy(true, "Calculando los cambios económicos...");

        try {
            const data = await request(
                `${API_URL}/preview`,
                {
                    method: "POST",
                    body: JSON.stringify(payload)
                }
            );

            validatePreviewResponse(data, payload);

            previewData = data;
            previewPayload = payload;

            renderPreview(data, payload);

        } catch (error) {
            invalidatePreview();

            showError(
                error.message ||
                "No se pudo generar la vista previa."
            );

        } finally {
            setBusy(false);
        }
    }

    function previewIsCurrent() {
        if (!previewData || !previewPayload) {
            return false;
        }

        try {
            return (
                JSON.stringify(buildPayload()) ===
                JSON.stringify(previewPayload)
            );

        } catch {
            return false;
        }
    }

    // ==========================================
    // CONFIRMACIÓN DE LA OPERACIÓN
    // ==========================================

    function appendSummaryLine(container, label, value) {
        const line = document.createElement("p");
        const title = document.createElement("strong");

        title.textContent = `${label}: `;

        line.appendChild(title);
        line.appendChild(
            document.createTextNode(String(value))
        );

        container.appendChild(line);
    }

    function updateConfirmationButton() {
        const validPreview =
            !!previewData && !!previewPayload;

        const needsConfirmation =
            validPreview &&
            previewPayload.actualizar_completados;

        elements.save.disabled =
            busy ||
            !validPreview ||
            elements.confirmationCard.hidden ||
            (
                needsConfirmation &&
                !elements.confirmCompleted.checked
            );
    }

    function openConfirmation() {
        if (busy) return;

        clearMessages();

        if (!previewIsCurrent()) {
            invalidatePreview(true);

            showError(
                "La configuración ha cambiado. Genera una nueva vista previa."
            );

            return;
        }

        const payload = previewPayload;
        const data = previewData;

        const summary = elements.confirmationSummary;

        summary.replaceChildren();

        appendSummaryLine(
            summary,
            "Voluntarios seleccionados",
            data.voluntarios_seleccionados
        );

        appendSummaryLine(
            summary,
            "Periodo",
            formatInterval(payload)
        );

        appendSummaryLine(
            summary,
            "Nuevo importe semanal",
            formatAmount(payload.importe_semanal)
        );

        appendSummaryLine(
            summary,
            "Actualizar configuración económica",
            payload.actualizar_configuracion ? "Sí" : "No"
        );

        appendSummaryLine(
            summary,
            "Actualizar formularios pendientes",
            payload.actualizar_pendientes ? "Sí" : "No"
        );

        appendSummaryLine(
            summary,
            "Actualizar formularios completados",
            payload.actualizar_completados ? "Sí" : "No"
        );

        appendSummaryLine(
            summary,
            "Pendientes afectados",
            data.pendientes_afectados
        );

        appendSummaryLine(
            summary,
            "Completados afectados",
            data.completados_afectados
        );

        appendSummaryLine(
            summary,
            "Configuraciones posteriores sustituidas",
            data.configuraciones_posteriores_sustituidas
        );

        elements.confirmCompleted.checked = false;

        elements.confirmationCompletedContainer.hidden =
            !payload.actualizar_completados;

        elements.confirmationCard.hidden = false;

        updateConfirmationButton();

        scrollToElement(elements.confirmationCard);
    }

    function cancelConfirmation() {
        if (busy) return;

        elements.confirmationCard.hidden = true;
        elements.confirmCompleted.checked = false;

        updateConfirmationButton();

        scrollToElement(elements.previewCard);
    }

    // ==========================================
    // VALIDAR RESULTADO DE LA OPERACIÓN
    // ==========================================

    function validateConfirmationResponse(data, payload) {
        if (
            data.success !== true ||
            typeof data.operacion_id !== "string" ||
            !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i
                .test(data.operacion_id) ||
            data.voluntarios_seleccionados !==
                payload.usernames.length ||
            !matchesSelectedUsers(data.resultados, payload) ||
            !isCount(data.pendientes_actualizados) ||
            !isCount(data.completados_actualizados) ||
            !isCount(data.formularios_actualizados) ||
            data.formularios_actualizados !==
                data.pendientes_actualizados +
                data.completados_actualizados
        ) {
            throw new Error(
                "No se ha podido verificar el resultado de la operación. " +
                "Consulta los importes antes de volver a intentarlo."
            );
        }

        let pending = 0;
        let completed = 0;

        for (const result of data.resultados) {
            if (
                typeof result.configuracion_modificada !== "boolean" ||
                !isCount(result.pendientes_actualizados) ||
                !isCount(result.completados_actualizados) ||
                !isCount(result.formularios_actualizados) ||
                result.formularios_actualizados !==
                    result.pendientes_actualizados +
                    result.completados_actualizados
            ) {
                throw new Error(
                    "No se ha podido verificar el detalle de la operación."
                );
            }

            pending += result.pendientes_actualizados;
            completed += result.completados_actualizados;
        }

        if (
            pending !== data.pendientes_actualizados ||
            completed !== data.completados_actualizados
        ) {
            throw new Error(
                "Los totales de la operación no coinciden."
            );
        }
    }

    // ==========================================
    // MOSTRAR RESULTADO
    // ==========================================

    function renderResult(data) {
        elements.resultVolunteers.textContent =
            formatCount(data.voluntarios_seleccionados);

        elements.resultPending.textContent =
            formatCount(data.pendientes_actualizados);

        elements.resultCompleted.textContent =
            formatCount(data.completados_actualizados);

        elements.resultTotal.textContent =
            formatCount(data.formularios_actualizados);

        elements.operationId.textContent =
            data.operacion_id;

        elements.resultTable.replaceChildren();

        const sorted = [...data.resultados].sort((a, b) =>
            String(a.full_name || a.username).localeCompare(
                String(b.full_name || b.username),
                "es"
            )
        );

        sorted.forEach(result => {
            const row = document.createElement("tr");

            appendCell(
                row,
                result.full_name || result.username
            );

            appendCell(
                row,
                formatAmount(result.importe_anterior),
                "previous-amount"
            );

            appendCell(
                row,
                formatAmount(result.importe_nuevo),
                "new-amount"
            );

            appendCell(
                row,
                result.configuracion_modificada ? "Sí" : "No"
            );

            appendCell(
                row,
                result.pendientes_actualizados
            );

            appendCell(
                row,
                result.completados_actualizados
            );

            elements.resultTable.appendChild(row);
        });

        elements.resultCard.hidden = false;
    }

    // ==========================================
    // APLICAR LOS CAMBIOS ECONÓMICOS
    // ==========================================

    async function confirmConfiguration() {
        if (
            busy ||
            elements.confirmationCard.hidden
        ) {
            return;
        }

        clearMessages();

        if (!previewIsCurrent()) {
            invalidatePreview(true);

            showError(
                "Debes generar una nueva vista previa antes de confirmar."
            );

            return;
        }

        const payload = {
            ...previewPayload,
            confirmar_completados:
                elements.confirmCompleted.checked,
            huella: previewData.huella
        };

        if (
            payload.actualizar_completados &&
            !payload.confirmar_completados
        ) {
            showError(
                "Debes confirmar expresamente la modificación de formularios completados."
            );

            return;
        }

        let operationResult = null;
        let mustReload = false;

        setBusy(true, "Aplicando los cambios económicos...");

        try {
            const data = await request(
                `${API_URL}/confirmar`,
                {
                    method: "POST",
                    body: JSON.stringify(payload)
                }
            );

            validateConfirmationResponse(data, payload);

            operationResult = data;

            invalidatePreview();

            elements.editCard.hidden = true;

        } catch (error) {
            if (error.status === 409) {
                invalidatePreview(true);

                showError(
                    "Los datos han cambiado. Genera una nueva vista previa antes de confirmar."
                );

            } else if (
                !error.status ||
                error.status >= 500
            ) {
                invalidatePreview();

                mustReload = true;

                showError(
                    "No se ha podido verificar el resultado de la operación. " +
                    "Es posible que los cambios se hayan aplicado. " +
                    "Revisa los importes antes de repetirla."
                );

            } else {
                invalidatePreview();

                showError(
                    error.message ||
                    "No se pudo completar la operación."
                );
            }

        } finally {
            setBusy(false);
        }

        // Recargar después de liberar el estado busy.
        // Evita el fallo existente en la versión anterior.

        if (operationResult) {
            renderResult(operationResult);

            const refreshed = await loadConfiguration({
                preserveResult: true,
                preserveMessages: true
            });

            if (refreshed) {
                showSuccess(
                    "Configuración económica actualizada correctamente."
                );
            } else {
                showError(
                    "La operación se ha completado, pero no se han podido recargar los importes. " +
                    "Pulsa Consultar importes para actualizar la tabla."
                );
            }

            scrollToElement(elements.resultCard);

        } else if (mustReload) {
            await loadConfiguration({
                preserveMessages: true
            });
        }
    }

    // ==========================================
    // CANCELAR O INICIAR NUEVA OPERACIÓN
    // ==========================================

    function cancelEditor() {
        if (busy) return;

        resetEditor();
        clearMessages();

        scrollToElement(elements.table);
    }

    function editPreview() {
        if (busy) return;

        invalidatePreview();
        clearMessages();

        scrollToElement(elements.editCard);
    }

    async function startNewOperation() {
        if (busy) return;

        resetResult();

        await loadConfiguration();

        scrollToElement(elements.table);
    }

    // ==========================================
    // EVENTOS
    // ==========================================

    function initializeEvents() {
        elements.volver.addEventListener("click", () => {
            if (busy) return;

            if (window.history.length > 1) {
                window.history.back();
            } else {
                window.location.href =
                    "interfaz_personalizada.html";
            }
        });

        elements.consultar.addEventListener("click", () => {
            loadConfiguration();
        });

        elements.year.addEventListener(
            "change",
            consultationPeriodChanged
        );

        elements.month.addEventListener(
            "change",
            consultationPeriodChanged
        );

        elements.search.addEventListener("input", () => {
            if (!busy) {
                renderVolunteers();
            }
        });

        elements.selectAll.addEventListener("change", () => {
            selectAllVolunteers(elements.selectAll.checked);
        });

        elements.clearSelection.addEventListener(
            "click",
            clearSelection
        );

        elements.configureSelected.addEventListener(
            "click",
            openEditor
        );

        elements.amount.addEventListener(
            "input",
            onConfigurationChanged
        );

        [
            elements.yearStart,
            elements.monthStart,
            elements.yearEnd,
            elements.monthEnd,
            elements.indefinite,
            elements.updateConfiguration,
            elements.updatePending,
            elements.updateCompleted
        ].forEach(control => {
            control.addEventListener(
                "change",
                onConfigurationChanged
            );
        });

        elements.cancel.addEventListener(
            "click",
            cancelEditor
        );

        elements.previewButton.addEventListener(
            "click",
            generatePreview
        );

        elements.editPreview.addEventListener(
            "click",
            editPreview
        );

        elements.continueConfirmation.addEventListener(
            "click",
            openConfirmation
        );

        elements.confirmCompleted.addEventListener(
            "change",
            updateConfirmationButton
        );

        elements.cancelConfirmation.addEventListener(
            "click",
            cancelConfirmation
        );

        elements.save.addEventListener(
            "click",
            confirmConfiguration
        );

        elements.newOperation.addEventListener(
            "click",
            startNewOperation
        );
    }

    // ==========================================
    // INICIALIZACIÓN
    // ==========================================

    function initialize() {
        const missingElements = Object.entries(elements)
            .filter(([, element]) => !element)
            .map(([name]) => name);

        if (missingElements.length > 0) {
            console.error(
                "Faltan elementos de configuración económica:",
                missingElements
            );

            if (elements.error) {
                showError(
                    "No se ha podido inicializar la pantalla de configuración económica."
                );
            }

            return;
        }

        initializeSelectors();
        initializeEvents();

        resetEditor();
        resetResult();

        updateSelectionControls();

        loadConfiguration();
    }

    initialize();

})();
