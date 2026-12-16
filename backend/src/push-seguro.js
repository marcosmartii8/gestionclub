// Dominios de servicios Web Push admitidos. Mantener el mismo criterio que
// public.push_endpoint_permitido en migracion_notificaciones_push.sql.
const DESTINO_PUSH = /^https:\/\/(?:fcm\.googleapis\.com|android\.googleapis\.com|updates\.push\.services\.mozilla\.com|push\.services\.mozilla\.com|(?:[a-z0-9-]+\.)*push\.apple\.com|(?:[a-z0-9-]+\.)*notify\.windows\.com)\/[^\s#\\\x00-\x1f\x7f]+$/;

export function esEndpointPushPermitido(endpoint) {
    return typeof endpoint === 'string' && endpoint.length <= 2048 &&
        DESTINO_PUSH.test(endpoint);
}

export async function enviarPushSeguro(webpush, subscription, payload) {
    if (!esEndpointPushPermitido(subscription?.endpoint)) {
        const error = new Error('Destino Push no permitido');
        error.code = 'PUSH_ENDPOINT_NO_PERMITIDO';
        throw error;
    }
    // No mantener recordatorios de liquidaciones durante semanas en cola.
    return webpush.sendNotification(subscription, payload, {
        TTL: 12 * 60 * 60,
        timeout: 10000
    });
}

export async function listarVoluntariosPushPendientes(supabase, year, month) {
    if (!Number.isInteger(year) || year < 2000 || year > 2100 ||
        !Number.isInteger(month) || month < 0 || month > 11) {
        throw new Error('Periodo Push no válido');
    }
    const limite = 200;
    const voluntarios = [];
    const vistos = new Set();
    let cursor = null;
    // No se asume que el límite de filas del API sea igual al solicitado.
    // Una página vacía marca el final; la RPC ordena por username.
    while (true) {
        const { data, error } = await supabase.rpc('listar_voluntarios_push_pendientes', {
            p_year: year, p_month: month, p_after_username: cursor, p_limite: limite
        });
        if (error) throw error;
        if (!Array.isArray(data) || data.length > limite) throw new Error('Página Push no válida');
        if (data.length === 0) return voluntarios;
        for (const user of data) {
            if (typeof user?.username !== 'string' || !user.username.trim() ||
                typeof user.club_code !== 'string' || !user.club_code.trim() ||
                user.club_code.toUpperCase() === 'SUPERADMIN' || vistos.has(user.username)) {
                throw new Error('Página Push inconsistente');
            }
            vistos.add(user.username);
            voluntarios.push(user);
        }
        cursor = data.at(-1).username;
    }
}
