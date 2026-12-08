
"use strict";

(() => {
    const API_URL = "/api/configuracion-economica";

    const MONTHS = [
        "Enero", "Febrero", "Marzo", "Abril",
        "Mayo", "Junio", "Julio", "Agosto",
        "Septiembre", "Octubre", "Noviembre", "Diciembre"
    ];

    const elements = {
        volver: document.getElementById("volver-button"),
        year: document.getElementById("year-select"),
        month: document.getElementById("month-select"),
        consultar: document.getElementById("consultar-button"),
        count: document.getElementById("volunteer-count"),
        loading: document.getElementById("loading-message"),
        error: document.getElementById("error-message"),
        success: document.getElementById("success-message"),
        table: document.getElementById("volunteers-table-body"),
        editCard: document.getElementById("edit-card"),
        selectedName: document.getElementById("selected-volunteer-name"),
        amount: document.getElementById("importe-semanal"),
        updatePending: document.getElementById("actualizar-pendientes"),
        cancel: document.getElementById("cancelar-button"),
        save: document.getElementById("guardar-button")
    };

    let volunteers = [];
    let selectedVolunteer = null;
    let loading = false;
    let saving = false;

    function getHeaders(json = false) {
        if (
            !window.AuthUtils ||
            typeof window.AuthUtils.getAuthHeaders !== "function"
        ) {
            throw new Error("No se ha podido cargar el sistema de autenticación.");
        }

        return {
            ...window.AuthUtils.getAuthHeaders(),
            ...(json ? { "Content-Type": "application/json" } : {})
        };
    }

    async function request(url, options = {}) {
        const response = await fetch(url, {
            ...options,
            headers: getHeaders(!!options.body)
        });

        let data;

        try {
            data = await response.json();
        } catch {
            throw new Error("El servidor ha devuelto una respuesta no válida.");
        }

        if (!response.ok) {
            throw new Error(
                data.message || `Error del servidor (${response.status}).`
            );
        }

        return data;
    }

    function showError(message) {
        elements.error.textContent = message;
        elements.error.hidden = false;
        elements.success.hidden = true;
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

    function formatAmount(value) {
        const amount = Number(value);

        if (!Number.isFinite(amount)) {
            return "—";
        }

        return amount.toLocaleString("es-ES", {
            minimumFractionDigits: 2,
            maximumFractionDigits: 2
        }) + " €";
    }

    function initializeSelectors() {
        const currentYear = new Date().getFullYear();

        elements.year.replaceChildren();
        elements.month.replaceChildren();

        for (
            let year = Math.max(2000, currentYear - 5);
            year <= Math.min(2100, currentYear + 2);
            year++
        ) {
            const option = document.createElement("option");
            option.value = String(year);
            option.textContent = String(year);
            elements.year.appendChild(option);
        }

        MONTHS.forEach((month, index) => {
            const option = document.createElement("option");
            option.value = String(index);
            option.textContent = month;
            elements.month.appendChild(option);
        });

        elements.year.value = String(currentYear);
        elements.month.value = String(new Date().getMonth());
    }

    function setLoading(value) {
        loading = value;
        elements.loading.hidden = !value;
        elements.consultar.disabled = value;
        elements.year.disabled = value;
        elements.month.disabled = value;
    }

    function closeEditor() {
        selectedVolunteer = null;
        elements.editCard.hidden = true;
        elements.amount.value = "";
        elements.updatePending.checked = false;
    }

    function selectVolunteer(volunteer) {
        selectedVolunteer = volunteer;

        elements.selectedName.textContent =
            volunteer.full_name || volunteer.username;

        elements.amount.value =
            Number(volunteer.importe_semanal).toFixed(2);

        elements.updatePending.checked = false;
        elements.editCard.hidden = false;

        elements.editCard.scrollIntoView({
            behavior: "smooth",
            block: "center"
        });
    }

    function renderVolunteers() {
        elements.table.replaceChildren();

        elements.count.textContent =
            `${volunteers.length} voluntario${volunteers.length !== 1 ? "s" : ""}`;

        if (volunteers.length === 0) {
            const row = document.createElement("tr");
            const cell = document.createElement("td");

            cell.colSpan = 4;
            cell.textContent = "No hay voluntarios disponibles para este periodo.";

            row.appendChild(cell);
            elements.table.appendChild(row);
            return;
        }

        const sorted = [...volunteers].sort((a, b) =>
            String(a.full_name || a.username).localeCompare(
                String(b.full_name || b.username),
                "es"
            )
        );

        sorted.forEach(volunteer => {
            const row = document.createElement("tr");

            const nameCell = document.createElement("td");
            nameCell.textContent =
                volunteer.full_name || volunteer.username;

            const usernameCell = document.createElement("td");
            usernameCell.textContent = volunteer.username;

            const amountCell = document.createElement("td");
            amountCell.textContent =
                formatAmount(volunteer.importe_semanal);

            const actionCell = document.createElement("td");

            const button = document.createElement("button");
            button.type = "button";
            button.className = "table-action";
            button.textContent = "Modificar";

            button.addEventListener("click", () => {
                selectVolunteer(volunteer);
            });

            actionCell.appendChild(button);

            row.append(
                nameCell,
                usernameCell,
                amountCell,
                actionCell
            );

            elements.table.appendChild(row);
        });
    }

    async function loadConfiguration(showNotification = false) {
        if (loading || saving) return;

        clearMessages();
        closeEditor();
        setLoading(true);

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
                throw new Error("La respuesta de configuración no es válida.");
            }

            volunteers = data.voluntarios;

            renderVolunteers();

            if (showNotification) {
                showSuccess("Configuración económica actualizada correctamente.");
            }

        } catch (error) {
            volunteers = [];
            renderVolunteers();
            showError(error.message || "No se pudieron cargar los importes.");

        } finally {
            setLoading(false);
        }
    }

    function validateAmount() {
        const raw = elements.amount.value.trim();

        if (!raw) {
            throw new Error("Introduce un importe semanal.");
        }

        if (!/^\d+(?:\.\d{1,2})?$/.test(raw)) {
            throw new Error("Introduce un importe válido con un máximo de dos decimales.");
        }

        const amount = Number(raw);

        if (
            !Number.isFinite(amount) ||
            amount < 0 ||
            amount > 99999999.99
        ) {
            throw new Error("El importe debe estar entre 0 y 99.999.999,99 €.");
        }

        return amount;
    }

    async function saveConfiguration() {
        if (saving || loading || !selectedVolunteer) return;

        clearMessages();

        let amount;

        try {
            amount = validateAmount();
        } catch (error) {
            showError(error.message);
            return;
        }

        const year = Number(elements.year.value);
        const month = Number(elements.month.value);
        const updatePending = elements.updatePending.checked;

        const confirmation = [
            "¿Confirmas el cambio de configuración económica?",
            "",
            `Voluntario: ${selectedVolunteer.full_name || selectedVolunteer.username}`,
            `Periodo: ${MONTHS[month]} ${year}`,
            `Nuevo importe: ${formatAmount(amount)}`,
            "",
            updatePending
                ? "También se actualizarán los formularios pendientes."
                : "Los formularios existentes no se actualizarán."
        ].join("\n");

        if (!window.confirm(confirmation)) {
            return;
        }

        saving = true;
        elements.save.disabled = true;
        elements.cancel.disabled = true;
        elements.consultar.disabled = true;

        try {
            const username = selectedVolunteer.username;

            const data = await request(
                `${API_URL}/${encodeURIComponent(username)}`,
                {
                    method: "PATCH",
                    body: JSON.stringify({
                        year,
                        month,
                        importe_semanal: amount,
                        actualizar_pendientes: updatePending
                    })
                }
            );

            if (
                data.success !== true ||
                data.username !== username ||
                !Number.isInteger(data.formularios_actualizados) ||
                data.formularios_actualizados < 0
            ) {
                throw new Error(
                    "No se ha podido confirmar el cambio económico."
                );
            }

            closeEditor();

            await loadConfiguration(true);

            if (data.formularios_actualizados > 0) {
                showSuccess(
                    `Importe actualizado. También se han actualizado ${data.formularios_actualizados} formularios pendientes.`
                );
            }

        } catch (error) {
            showError(error.message || "No se pudo guardar la configuración.");

        } finally {
            saving = false;
            elements.save.disabled = false;
            elements.cancel.disabled = false;
            elements.consultar.disabled = false;
        }
    }

    function initialize() {
        initializeSelectors();

        elements.volver.addEventListener("click", () => {
            if (window.history.length > 1) {
                window.history.back();
            } else {
                window.location.href = "interfaz_personalizada.html";
            }
        });

        elements.consultar.addEventListener("click", () => {
            loadConfiguration();
        });

        elements.cancel.addEventListener("click", closeEditor);

        elements.save.addEventListener("click", saveConfiguration);

        loadConfiguration();
    }

    initialize();

})();
