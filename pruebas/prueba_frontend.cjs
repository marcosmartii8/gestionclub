const fs = require('node:fs');
const vm = require('node:vm');
const assert = require('node:assert/strict');
const path = require('node:path');
const base = path.resolve(__dirname, '..');
const version = '2026-12-22-v1';
const estado = validado => ({ version, validado, registradoAt: validado ? '2026-12-22T12:00:00Z' : null });
const esperar = () => new Promise(resolve => setImmediate(resolve));

async function perfil() {
  const script = fs.readFileSync(path.join(base,'frontend/js/editar_perfil.js'),'utf8');
  const i = script.indexOf('    function iniciarValidacionAcuerdo(');
  const j = script.indexOf('    saveButton.onclick', i);
  assert(i >= 0 && j > i);
  const nodes = {
    '#validar-acuerdo-club': { checked:false, disabled:true, addEventListener(event,fn){assert.equal(event,'change');this.change=fn;} },
    '#validacion-acuerdo-estado': { textContent:'' },
    '#reintentar-validacion-acuerdo': { hidden:true }
  };
  const seccion = { setAttribute(){}, querySelector(s){return nodes[s];} };
  let validado = false, falla = false;
  const sandbox = { document:{createElement(){return seccion;}}, getAuthHeaders:e=>e||{},
    fetch:async(url,opts)=>{
      assert.equal(url,'/api/acuerdo-voluntariado/validacion');
      if(falla) throw Error('sin conexión');
      if(opts.method==='PATCH'){
        const data=JSON.parse(opts.body);
        assert.equal(data.version,version);
        assert.equal(typeof data.validado,'boolean');
        validado=data.validado;
      }
      return {ok:true,json:async()=>estado(validado)};
    }
  };
  vm.runInNewContext(script.slice(i,j),sandbox);
  sandbox.iniciarValidacionAcuerdo({insertAdjacentElement(where,el){assert.equal(where,'afterend');assert.equal(el,seccion);}});
  const checkbox=nodes['#validar-acuerdo-club'], status=nodes['#validacion-acuerdo-estado'], retry=nodes['#reintentar-validacion-acuerdo'];
  assert.equal(checkbox.disabled,true);
  await esperar();
  assert.equal(checkbox.checked,false);
  assert.equal(checkbox.disabled,false);
  assert.match(status.textContent,/bloqueada/);
  checkbox.checked=true;
  await checkbox.change();
  assert.equal(checkbox.checked,true);
  assert.match(status.textContent,/permitida/);
  checkbox.checked=false;
  await checkbox.change();
  assert.equal(checkbox.checked,false);
  assert.match(status.textContent,/bloqueada/);
  falla=true;
  checkbox.checked=true;
  await checkbox.change();
  assert.equal(checkbox.disabled,true);
  assert.equal(retry.hidden,false);
  assert.match(status.textContent,/No se ha podido confirmar/);
  falla=false;
  await retry.onclick();
  assert.equal(checkbox.disabled,false);
  assert.equal(checkbox.checked,false);
  console.log('PASS: casilla del perfil, confirmación, revocación y recuperación de error');
}
async function pdf() {
  // Utiliza la biblioteca jsPDF original del proyecto.
  const jsPDF = require(process.env.GESTDEVOL_JSPDF || path.join(base,'frontend/js/jspdf.umd.min.js')).jsPDF;
  const script = fs.readFileSync(path.join(base,'frontend/js/ver_usuarios.js'),'utf8');
  const i=script.indexOf('    async function descargarAcuerdo(');
  const j=script.indexOf('    window.descargarAcuerdo = descargarAcuerdo;',i);
  assert(i>=0 && j>i);
  const docPath=process.env.GESTDEVOL_PDF_PRUEBA || path.join(__dirname,'acuerdo_ficticio.pdf');
  let guardados=0, mensaje, permitido=false;
  function PDF(options) {
    const doc = new jsPDF(options);
    doc.save=()=>{fs.writeFileSync(docPath, Buffer.from(doc.output('arraybuffer')));guardados++;};
    return doc;
  }
  const data={acuerdoVersion:version,missing:[],club:{legalName:'Club ficticio',registeredAddress:'Domicilio de prueba',registryName:'Registro de prueba',registrySection:'1',registryNumber:'7',registryDate:'2020-01-01',presidentName:'Presidente ficticio',presidentDni:'TEST',signatureCity:'Ciudad'},user:{fullName:'Voluntario ficticio',dni:'TEST',address:'Domicilio ficticio',city:'Ciudad',postalCode:'00000'}};
  const sandbox={window:{jspdf:{jsPDF:PDF}},getAuthHeaders:()=>({}),notify:(m,t)=>{mensaje={m,t};},fetch:async(url,opts)=>{
    assert.match(url,/\/acuerdo\?version=2026-12-22-v1$/);
    assert.equal(opts.cache,'no-store');
    return {ok:permitido,json:async()=>permitido?data:{message:'El líder debe validar el acuerdo desde su perfil.'}};
  }};
  vm.runInNewContext(script.slice(i,j),sandbox);
  await sandbox.descargarAcuerdo('voluntario_ficticio');
  assert.equal(guardados,0);
  assert.equal(mensaje.t,'error');
  permitido=true;
  await sandbox.descargarAcuerdo('voluntario_ficticio');
  assert.equal(guardados,1);
  assert.equal(mensaje.t,'success');
  assert.equal(fs.readFileSync(docPath).subarray(0,4).toString(),'%PDF');
  console.log('PASS: descarga bloqueada sin validar; jsPDF genera el documento cuando se autoriza');
}
(async()=>{ await perfil(); await pdf(); })().catch(error=>{console.error(error);process.exitCode=1;});
