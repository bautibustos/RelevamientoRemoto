"""Recurso PC. No depende del módulo de monitores."""
import sqlite3
from typing import Literal

from fastapi import APIRouter, Depends, HTTPException, Query
from pydantic import BaseModel, Field, field_validator

import config
from api.database import get_db
from api import relevamiento
from api.red import NOMBRE_VALIDO, hacer_ping
from api.v1.comunes import Area, Situacion, area_o_none, limpiar, verificar_area
from db import db_manager

router = APIRouter(prefix='/pc', tags=['PC'])

# 'relevando' no se guarda en la base: es una PC 'pendiente' que un validador tomó y todavía
# no terminó (reclamado_en vigente). Así la base sigue siendo compatible con la versión anterior.
Estado = Literal['pendiente', 'relevando', 'ok', 'sin_respuesta', 'error']


# ---------------------------------------------------------------- modelos
def _validar_nombre(v):
    v = limpiar(v)
    if isinstance(v, str):
        v = v.upper()
        if not NOMBRE_VALIDO.match(v):
            raise ValueError('El nombre solo puede tener letras, números, punto, guion y guion bajo, '
                             'y no puede empezar con guion.')
    return v


class PCCrear(BaseModel):
    nombre: str = Field(min_length=1, max_length=50, examples=['PC0002'])
    area_id: int = Field(gt=0, examples=[1], description='Id del área (GET /api/v1/areas).')
    piso: str = Field(min_length=1, max_length=20, examples=['6'], description='Texto libre: "6", "PB", "EP"...')
    red: str | None = Field(None, max_length=50, description='Opcional. Red o segmento del equipo.')

    @field_validator('nombre', mode='before')
    @classmethod
    def _nombre(cls, v):
        return _validar_nombre(v)

    @field_validator('piso', 'red', mode='before')
    @classmethod
    def _piso(cls, v):
        return limpiar(v)


RamTipo = Literal['DDR1', 'DDR2', 'DDR3', 'DDR4', 'DDR5']
Tecnologia = Literal['SSD', 'HDD', 'desconocido']
Bus = Literal['NVMe', 'SATA', 'ATA', 'SAS', 'SCSI', 'RAID', 'otro']


class MemoriaEditar(BaseModel):
    capacidad_gb: float = Field(gt=0, le=1024, examples=[16])
    mhz: int | None = Field(None, gt=0, le=20000, examples=[2666])


class DiscoEditar(BaseModel):
    marca: str | None = Field(None, max_length=50, examples=['Kingston'])
    tecnologia: Tecnologia = 'desconocido'
    bus: Bus | None = None
    capacidad_gb: float | None = Field(None, gt=0, examples=[480])

    @field_validator('marca', mode='before')
    @classmethod
    def _marca(cls, v):
        return limpiar(v)


# campos de texto o número que se copian tal cual a la tabla equipos
_EDITABLES_TEXTO = ('so', 'usuario', 'cpu_familia', 'cpu_modelo', 'placa_fabricante', 'placa_modelo', 'video', 'red')


class PCEditar(BaseModel):
    """Solo se modifican los campos enviados. Para corregir a mano lo que el relevamiento no trajo o trajo mal.

    `memorias` y `discos`, si se envían, reemplazan la lista completa ([] la deja vacía).
    """
    nombre: str = Field(None, min_length=1, max_length=50)
    area_id: int = Field(None, gt=0)
    piso: str = Field(None, min_length=1, max_length=20)
    red: str | None = Field(None, max_length=50)
    so: str | None = Field(None, max_length=100)
    usuario: str | None = Field(None, max_length=100)
    cpu_familia: str | None = Field(None, max_length=50)
    cpu_modelo: str | None = Field(None, max_length=50)
    cpu_ghz: float | None = Field(None, gt=0, le=10)
    placa_fabricante: str | None = Field(None, max_length=100)
    placa_modelo: str | None = Field(None, max_length=100)
    video: str | None = Field(None, max_length=150)
    ram_tipo: RamTipo | None = None
    situacion: Situacion = Field(None, description='en_uso, disponible (de reserva) o baja.')
    memorias: list[MemoriaEditar] = Field(None, max_length=16)
    discos: list[DiscoEditar] = Field(None, max_length=16)

    @field_validator('nombre', mode='before')
    @classmethod
    def _nombre(cls, v):
        return _validar_nombre(v)

    @field_validator('piso', *_EDITABLES_TEXTO, mode='before')
    @classmethod
    def _texto(cls, v):
        return limpiar(v)


class PCManual(PCEditar):
    """Alta a mano de una PC que no está conectada a la red: ubicación y el hardware que se conozca."""
    nombre: str = Field(min_length=1, max_length=50, examples=['PC0002'])
    area_id: int = Field(gt=0, examples=[1])
    piso: str = Field(min_length=1, max_length=20, examples=['6'])
    situacion: Situacion = 'en_uso'
    memorias: list[MemoriaEditar] = Field([], max_length=16)
    discos: list[DiscoEditar] = Field([], max_length=16)


class Ping(BaseModel):
    responde: bool
    detalle: str


class Disco(BaseModel):
    id: int
    marca: str | None
    tecnologia: str
    bus: str | None
    capacidad_gb: float | None


class PC(BaseModel):
    id: int
    nombre: str
    piso: str | None
    area: Area | None
    red: str | None
    situacion: Situacion = Field(description='Uso del equipo: en_uso, disponible o baja.')
    estado: Estado
    relevando_por: str | None = Field(None, description='Validador que la está relevando (estado "relevando").')
    ultimo_error: str | None
    fecha_relevamiento: str | None
    so: str | None
    usuario: str | None
    cpu_nombre: str | None
    cpu_familia: str | None
    cpu_modelo: str | None
    cpu_ghz: float | None
    placa_fabricante: str | None
    placa_modelo: str | None
    video: str | None
    ram_tipo: str | None
    ram_total_gb: float | None = Field(description='Suma de los módulos de RAM')
    ram_modulos: int = Field(description='Cantidad de módulos de RAM')


class Memoria(BaseModel):
    id: int
    capacidad_gb: float
    mhz: int | None


class PCDetalle(PC):
    memorias: list[Memoria]
    discos: list[Disco]


class PCCreada(PC):
    ping: Ping | None = Field(description='Resultado del ping. null en modo "carga": lo hace el validador.')


class Relevamiento(BaseModel):
    ok: bool
    detalle: str
    en_cola: bool = Field(False, description='true en modo "carga": la PC quedó en cola para el validador '
                                             'y el resultado se ve consultando la PC (GET /pc/{id}).')


class Prueba(BaseModel):
    ok: bool
    detalle: str


class PruebaConexion(BaseModel):
    ping: Prueba
    wmi: Prueba | None = Field(description='Vacío si el ping falló (no se intenta WMI).')


class PCRelevada(PCDetalle):
    relevamiento: Relevamiento


# ---------------------------------------------------------------- consultas
_CAMPOS = (
    'id', 'nombre', 'piso', 'red', 'situacion', 'estado', 'ultimo_error', 'fecha_relevamiento', 'so', 'usuario',
    'cpu_nombre', 'cpu_familia', 'cpu_modelo', 'cpu_ghz', 'placa_fabricante', 'placa_modelo', 'video',
    'ram_tipo',
)
_SELECT = f"""
    SELECT {', '.join('e.' + c for c in _CAMPOS)}, e.reclamado_por, e.reclamado_en,
           a.id AS area_id, a.nombre AS area_nombre,
           (SELECT SUM(m.capacidad_gb) FROM memorias m WHERE m.equipo_id = e.id) AS ram_total_gb,
           (SELECT COUNT(*) FROM memorias m WHERE m.equipo_id = e.id) AS ram_modulos
    FROM equipos e LEFT JOIN areas a ON a.id = e.area_id
"""

# condición SQL de "un validador la está relevando ahora" (el parámetro es db_manager.limite_reclamo())
_RELEVANDO = "(e.estado = 'pendiente' AND e.reclamado_en IS NOT NULL AND e.reclamado_en >= ?)"


def _a_dict(fila):
    pc = {c: fila[c] for c in (*_CAMPOS, 'ram_total_gb', 'ram_modulos')}
    pc['area'] = area_o_none(fila['area_id'], fila['area_nombre'])
    relevando = (fila['estado'] == 'pendiente' and fila['reclamado_en'] is not None
                 and fila['reclamado_en'] >= db_manager.limite_reclamo())
    if relevando:
        pc['estado'] = 'relevando'
    pc['relevando_por'] = fila['reclamado_por'] if relevando else None
    return pc


# ---------------------------------------------------------------- endpoints
@router.get('', response_model=list[PC], summary='Listar PCs')
def listar_pcs(
    q: str | None = Query(None, description='Parte del nombre del equipo'),
    area_id: int | None = Query(None),
    piso: str | None = Query(None),
    estado: Estado | None = Query(None),
    situacion: Situacion | None = Query(None),
    con: sqlite3.Connection = Depends(get_db),
):
    condiciones, params = [], []
    if q and q.strip():
        # se escapan % y _ para que se busquen como texto literal
        patron = q.strip().replace('\\', '\\\\').replace('%', '\\%').replace('_', '\\_')
        condiciones.append("e.nombre LIKE ? ESCAPE '\\'"); params.append(f'%{patron}%')
    if area_id is not None:
        condiciones.append('e.area_id = ?'); params.append(area_id)
    if piso:
        condiciones.append('e.piso = ? COLLATE NOCASE'); params.append(piso.strip())
    if estado == 'relevando':
        condiciones.append(_RELEVANDO); params.append(db_manager.limite_reclamo())
    elif estado == 'pendiente':
        condiciones.append(f"e.estado = 'pendiente' AND NOT {_RELEVANDO}"); params.append(db_manager.limite_reclamo())
    elif estado:
        condiciones.append('e.estado = ?'); params.append(estado)
    if situacion:
        condiciones.append('e.situacion = ?'); params.append(situacion)
    where = f"WHERE {' AND '.join(condiciones)}" if condiciones else ''
    return [_a_dict(f) for f in con.execute(f'{_SELECT} {where} ORDER BY e.nombre', params)]


@router.get('/{pc_id}', response_model=PCDetalle, summary='Ver una PC con sus módulos de RAM y discos')
def ver_pc(pc_id: int, con: sqlite3.Connection = Depends(get_db)):
    fila = con.execute(f'{_SELECT} WHERE e.id = ?', (pc_id,)).fetchone()
    if not fila:
        raise HTTPException(404, f'No existe la PC {pc_id}')
    pc = _a_dict(fila)
    pc['memorias'] = [dict(m) for m in con.execute(
        'SELECT id, capacidad_gb, mhz FROM memorias WHERE equipo_id = ? ORDER BY capacidad_gb DESC, id', (pc_id,),
    )]
    pc['discos'] = [dict(d) for d in con.execute(
        'SELECT id, marca, tecnologia, bus, capacidad_gb FROM discos WHERE equipo_id = ? ORDER BY id',
        (pc_id,),
    )]
    return pc


@router.post('', response_model=PCCreada, status_code=201, summary='Cargar una PC',
             description='Da de alta la PC y le hace un ping. Si responde queda "pendiente" de relevar; '
                         'si no, queda "sin_respuesta". El resultado del ping vuelve en el campo "ping". '
                         'En modo "carga" no hace ping: la PC queda "pendiente" y "ping" vuelve null; '
                         'el validador de adentro de la red la releva.')
def crear_pc(datos: PCCrear, con: sqlite3.Connection = Depends(get_db)):
    verificar_area(con, datos.area_id)
    with con:
        try:
            cur = con.execute(
                'INSERT INTO equipos (nombre, piso, area_id, red) VALUES (?,?,?,?)',
                (datos.nombre, datos.piso, datos.area_id, datos.red),
            )
        except sqlite3.IntegrityError:
            raise HTTPException(409, f'Ya existe la PC {datos.nombre}')
    pc_id = cur.lastrowid

    ping = None
    if config.modo_api() == 'normal':
        # el ping se hace con la PC ya guardada: si falla, el alta no se pierde
        ping = hacer_ping(datos.nombre)
        if not ping.responde:
            with con:
                con.execute("UPDATE equipos SET estado = 'sin_respuesta', ultimo_error = ? WHERE id = ?",
                            (ping.detalle, pc_id))

    pc = _a_dict(con.execute(f'{_SELECT} WHERE e.id = ?', (pc_id,)).fetchone())
    pc['ping'] = None if ping is None else {'responde': ping.responde, 'detalle': ping.detalle}
    return pc


SIN_RED = 'Cargada a mano: el equipo no está conectado a la red.'


@router.post('/manual', response_model=PCDetalle, status_code=201, summary='Cargar a mano una PC sin red',
             description='Da de alta una PC que no está conectada a la red, con el hardware que se conozca. '
                         'No le hace ping ni la pone en cola: queda "sin_respuesta" con un aviso en '
                         '"ultimo_error". Si más adelante se conecta, se puede relevar (POST /pc/{id}/relevar).')
def crear_pc_manual(datos: PCManual, con: sqlite3.Connection = Depends(get_db)):
    verificar_area(con, datos.area_id)
    campos = datos.model_dump(exclude={'memorias', 'discos'})
    campos.update(estado='sin_respuesta', ultimo_error=SIN_RED)
    with con:
        try:
            cur = con.execute(
                f'INSERT INTO equipos ({", ".join(campos)}) VALUES ({", ".join("?" * len(campos))})',
                tuple(campos.values()),
            )
        except sqlite3.IntegrityError:
            raise HTTPException(409, f'Ya existe la PC {datos.nombre}')
        pc_id = cur.lastrowid
        con.executemany('INSERT INTO memorias (equipo_id, capacidad_gb, mhz) VALUES (?,?,?)',
                        [(pc_id, m.capacidad_gb, m.mhz) for m in datos.memorias])
        con.executemany('INSERT INTO discos (equipo_id, marca, tecnologia, bus, capacidad_gb) VALUES (?,?,?,?,?)',
                        [(pc_id, d.marca, d.tecnologia, d.bus, d.capacidad_gb) for d in datos.discos])
    return ver_pc(pc_id, con)


@router.patch('/{pc_id}', response_model=PCDetalle, summary='Editar una PC',
              description='Modifica ubicación y hardware. Solo cambia los campos enviados; '
                          '"memorias" y "discos" reemplazan la lista completa. Devuelve la PC con sus módulos y discos.')
def editar_pc(pc_id: int, datos: PCEditar, con: sqlite3.Connection = Depends(get_db)):
    if not con.execute('SELECT 1 FROM equipos WHERE id = ?', (pc_id,)).fetchone():
        raise HTTPException(404, f'No existe la PC {pc_id}')
    cambios = datos.model_dump(exclude_unset=True)
    for campo in ('nombre', 'area_id', 'piso', 'situacion', 'memorias', 'discos'):
        if campo in cambios and cambios[campo] is None:
            raise HTTPException(422, f'El campo {campo} no puede quedar vacío.')
    if 'area_id' in cambios:
        verificar_area(con, cambios['area_id'])
    memorias = cambios.pop('memorias', None)
    discos = cambios.pop('discos', None)

    with con:
        if cambios:
            columnas = ', '.join(f'{c} = ?' for c in cambios)
            try:
                con.execute(f'UPDATE equipos SET {columnas} WHERE id = ?', (*cambios.values(), pc_id))
            except sqlite3.IntegrityError:
                raise HTTPException(409, f'Ya existe la PC {cambios.get("nombre")}')
        if memorias is not None:
            con.execute('DELETE FROM memorias WHERE equipo_id = ?', (pc_id,))
            con.executemany('INSERT INTO memorias (equipo_id, capacidad_gb, mhz) VALUES (?,?,?)',
                            [(pc_id, m['capacidad_gb'], m['mhz']) for m in memorias])
        if discos is not None:
            con.execute('DELETE FROM discos WHERE equipo_id = ?', (pc_id,))
            con.executemany('INSERT INTO discos (equipo_id, marca, tecnologia, bus, capacidad_gb) VALUES (?,?,?,?,?)',
                            [(pc_id, d['marca'], d['tecnologia'], d['bus'], d['capacidad_gb']) for d in discos])
    return ver_pc(pc_id, con)


@router.delete('/{pc_id}', status_code=204, summary='Borrar una PC',
               description='Borra la PC con sus módulos de RAM y discos. Los monitores que tenía conectados '
                           'no se borran: quedan sin PC asignada. Si un validador la está relevando en ese momento '
                           'responde 409.')
def borrar_pc(pc_id: int, con: sqlite3.Connection = Depends(get_db)):
    with con:
        # los monitores quedan sueltos por ON DELETE SET NULL; memorias y discos se van por CASCADE.
        # Si un validador la está relevando no se borra: al terminar la volvería a crear por nombre.
        borradas = con.execute(
            f'DELETE FROM equipos WHERE id = ? AND NOT {_RELEVANDO.replace("e.", "")}',
            (pc_id, db_manager.limite_reclamo()),
        ).rowcount
    if borradas == 0:
        fila = con.execute('SELECT nombre FROM equipos WHERE id = ?', (pc_id,)).fetchone()
        if not fila:
            raise HTTPException(404, f'No existe la PC {pc_id}')
        raise HTTPException(409, f'Un validador está relevando {fila["nombre"]} en este momento. '
                                 'Esperá a que termine para borrarla.')


@router.post('/{pc_id}/relevar', response_model=PCRelevada, summary='Volver a relevar una PC',
             description='Hace ping al equipo y, si responde, consulta su hardware por WMI y lo guarda '
                         '(reemplaza módulos de RAM y discos). Si falla, la PC queda "sin_respuesta" o "error" '
                         'y conserva el último hardware conocido. Puede tardar hasta un minuto. '
                         'En modo "carga" no releva: deja la PC "pendiente" en la cola del validador y '
                         'responde enseguida con relevamiento.en_cola = true.')
def relevar_pc(pc_id: int, con: sqlite3.Connection = Depends(get_db)):
    fila = con.execute(
        'SELECT e.nombre, e.piso, e.red, a.nombre AS area FROM equipos e '
        'LEFT JOIN areas a ON a.id = e.area_id WHERE e.id = ?', (pc_id,),
    ).fetchone()
    if not fila:
        raise HTTPException(404, f'No existe la PC {pc_id}')
    nombre, piso, red, area = fila['nombre'], fila['piso'], fila['red'], fila['area']

    if config.modo_api() == 'carga':
        db_manager.RUTA_DB = relevamiento.RUTA_DB  # la misma base que usa la API
        db_manager.encolar(pc_id)
        resultado = {'ok': False, 'en_cola': True,
                     'detalle': 'Quedó en cola: el validador de adentro de la red la va a relevar.'}
    else:
        ok, detalle = relevamiento.relevar_y_guardar(nombre, piso, area, red)
        resultado = {'ok': ok, 'detalle': detalle}

    pc = ver_pc(pc_id, con)
    pc['relevamiento'] = resultado
    return pc


@router.post('/{pc_id}/probar', response_model=PruebaConexion, summary='Probar ping y WMI',
             description='Hace ping al equipo y, si responde, una conexión corta por WMI. '
                         'No guarda nada ni cambia el estado: es solo un diagnóstico. '
                         'Para actualizar el hardware usar POST /pc/{id}/relevar.')
def probar_pc(pc_id: int, con: sqlite3.Connection = Depends(get_db)):
    fila = con.execute('SELECT nombre FROM equipos WHERE id = ?', (pc_id,)).fetchone()
    if not fila:
        raise HTTPException(404, f'No existe la PC {pc_id}')
    if config.modo_api() == 'carga':
        raise HTTPException(409, 'Esta API está en modo carga y no llega a los equipos: '
                                 'la prueba se hace desde la PC de adentro de la red. Usá "Volver a relevar".')
    ping = hacer_ping(fila['nombre'])
    resultado = {'ping': {'ok': ping.responde, 'detalle': ping.detalle}, 'wmi': None}
    if ping.responde:
        ok, detalle = relevamiento.probar_wmi(fila['nombre'])
        resultado['wmi'] = {'ok': ok, 'detalle': detalle}
    return resultado
