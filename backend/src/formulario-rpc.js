export function prepararDatosFormularioRPC({
  formularioData,
  desplazamientos,
  gastosTransporte,
  gastosDietas,
  modificadoPor
}) {
  return {
    p_formulario: formularioData,

    p_desplazamientos: (desplazamientos || [])
      .filter(d => d && (d.date || d.locality || d.place || d.km))
      .map(d => ({
        fecha: d.date || null,
        localidad: d.locality || '',
        lugar: d.place || '',
        km: Number(d.km || 0)
      })),

    p_gastos_transporte: (gastosTransporte || [])
      .filter(g => g && (g.date || g.concept || g.amount || g.fileUrl || g.url))
      .map(g => ({
    id: g.id || null,
    fecha: g.date || null,
    concepto: g.concept || '',
    importe: Number(g.amount || 0),
    archivo: g.fileUrl || g.url || null
})),

    p_gastos_dietas: (gastosDietas || [])
      .filter(g => g && (g.date || g.concept || g.amount || g.fileUrl || g.url))
      .map(g => ({
    id: g.id || null,
    fecha: g.date || null,
    concepto: g.concept || '',
    importe: Number(g.amount || 0),
    archivo: g.fileUrl || g.url || null
})),

    p_modificado_por: modificadoPor
  };
}
