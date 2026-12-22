// La versión identifica el modelo completo (incluida la quinta cláusula).
// Al publicar un modelo nuevo, cambiar la versión en SQL, backend y frontend.
export const ACUERDO_VERSION = '2026-12-22-v1';

export function puedeValidarAcuerdo(requester) {
  return requester?.source === 'jwt' &&
    requester.role === 'lider' &&
    typeof requester.username === 'string' &&
    requester.username.trim() !== '' &&
    requester.username.toLowerCase() !== 'superadmin' &&
    typeof requester.clubCode === 'string' &&
    requester.clubCode.trim() !== '' &&
    requester.clubCode.trim().toUpperCase() !== 'SUPERADMIN';
}

export async function obtenerValidacionAcuerdo(supabase, requester, validado = null) {
  if (!puedeValidarAcuerdo(requester)) {
    throw Object.assign(new Error('Líder no autorizado'), { code: '42501' });
  }
  if (validado !== null && typeof validado !== 'boolean') {
    throw Object.assign(new Error('Validación no válida'), { code: '22023' });
  }
  const { data, error } = await supabase.rpc('gestionar_validacion_acuerdo_voluntariado', {
    p_solicitante: requester.username,
    p_club_code: requester.clubCode,
    p_version: ACUERDO_VERSION,
    p_validado: validado
  });
  if (error) throw error;
  if (!data || data.version !== ACUERDO_VERSION || typeof data.validado !== 'boolean' ||
      (data.registradoAt !== null &&
        (typeof data.registradoAt !== 'string' || !Number.isFinite(Date.parse(data.registradoAt)))) ||
      (data.validado && !data.registradoAt) ||
      (validado !== null && data.validado !== validado)) {
    throw new Error('Respuesta de validación no válida');
  }
  return {
    version: data.version,
    validado: data.validado,
    registradoAt: data.registradoAt
  };
}

export function registerAcuerdoValidacionRoutes({ app, supabase, requireRole, logSafeError }) {
  const path = '/api/acuerdo-voluntariado/validacion';
  const gestionar = async (req, res, modificar) => {
    res.set('Cache-Control', 'no-store');
    if (!puedeValidarAcuerdo(req.requester)) {
      return res.status(403).json({ message: 'Solo el líder de un club puede validar el acuerdo' });
    }
    let validado = null;
    if (modificar) {
      const body = req.body;
      if (!body || typeof body !== 'object' || Array.isArray(body) ||
          Object.keys(body).length !== 2 ||
          typeof body.validado !== 'boolean' || typeof body.version !== 'string') {
        return res.status(400).json({ message: 'Validación no válida' });
      }
      if (body.version !== ACUERDO_VERSION) {
        return res.status(409).json({ message: 'El modelo ha cambiado. Recarga el perfil.' });
      }
      validado = body.validado;
    }
    try {
      return res.json(await obtenerValidacionAcuerdo(supabase, req.requester, validado));
    } catch (error) {
      if (error?.code === '42501') {
        return res.status(403).json({ message: 'Líder no autorizado para este club' });
      }
      logSafeError('Error consultando o guardando la validación del acuerdo:', error);
      return res.status(503).json({ message: 'No se ha podido confirmar la validación del acuerdo. Inténtalo de nuevo.' });
    }
  };
  app.get(path, requireRole(['lider']), (req, res) => gestionar(req, res, false));
  app.patch(path, requireRole(['lider']), (req, res) => gestionar(req, res, true));
}
