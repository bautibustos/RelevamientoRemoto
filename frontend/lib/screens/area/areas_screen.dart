import 'package:material_ui/material_ui.dart';

import '../../api/api_client.dart';
import '../../api/api_scope.dart';
import '../../models/area.dart';
import '../../rutas.dart';
import '../../widgets/aviso.dart';
import '../../widgets/estado_carga.dart';
import '../../widgets/pantalla_modulo.dart';
import 'cargar_area_screen.dart';

/// Pantalla principal del módulo Áreas: búsqueda por nombre y botón Agregar.
/// Las áreas son pocas, así que se traen todas y se filtran en la app.
enum _Accion { editar, borrar }

class AreasScreen extends StatefulWidget {
  const AreasScreen({super.key});

  @override
  State<AreasScreen> createState() => _AreasScreenState();
}

class _AreasScreenState extends State<AreasScreen> {
  final _busqueda = TextEditingController();
  Future<List<Area>>? _areas;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _areas ??= ApiScope.of(context).areas();
  }

  @override
  void dispose() {
    _busqueda.dispose();
    super.dispose();
  }

  void _recargar() {
    final nuevas = ApiScope.of(context).areas();
    setState(() {
      _areas = nuevas;
    });
  }

  /// Arrastrar para actualizar.
  Future<void> _actualizar() {
    _recargar();
    return _areas!.then((_) {}, onError: (_) {});
  }

  Future<void> _editar(Area area) async {
    final guardada = await Navigator.of(context)
        .push<bool>(MaterialPageRoute(builder: (_) => CargarAreaScreen(area: area)));
    if (guardada == true && mounted) _recargar();
  }

  /// Solo se borran áreas vacías: si tiene equipos se explica qué hacer en vez de intentar.
  Future<void> _borrar(Area area) async {
    final pcs = area.cantidadPc ?? 0;
    final monitores = area.cantidadMonitores ?? 0;
    if (pcs > 0 || monitores > 0) {
      final equipos = [
        if (pcs > 0) _cantidad(pcs, 'PC', 'PCs'),
        if (monitores > 0) _cantidad(monitores, 'monitor', 'monitores'),
      ].join(' y ');
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('No se puede borrar ${area.nombre}'),
          content: Text('Todavía tiene $equipos. Pasalos a otra área (editando cada equipo) y después borrala.'),
          actions: [TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Entendido'))],
        ),
      );
      return;
    }

    final tema = Theme.of(context);
    final confirmado = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        icon: Icon(Icons.delete_outline, color: tema.colorScheme.error),
        title: Text('¿Borrar ${area.nombre}?'),
        content: const Text('El área no tiene PCs ni monitores. No se puede deshacer.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Cancelar')),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: tema.colorScheme.error,
              foregroundColor: tema.colorScheme.onError,
            ),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Borrar'),
          ),
        ],
      ),
    );
    if (confirmado != true || !mounted) return;

    try {
      await ApiScope.of(context).borrarArea(area.id);
      if (!mounted) return;
      mostrarAviso(context, titulo: 'Área ${area.nombre} borrada');
    } on ApiException catch (e) {
      // por ejemplo, alguien le cargó un equipo mientras tanto
      if (mounted) mostrarAviso(context, titulo: 'No se pudo borrar', detalle: e.mensaje, tipo: TipoAviso.alerta);
    }
    if (mounted) _recargar();
  }

  Future<void> _agregar() async {
    final guardada = await Navigator.of(context).pushNamed<bool>(Rutas.areaCargar);
    if (guardada == true && mounted) _recargar();
  }

  @override
  Widget build(BuildContext context) {
    return PantallaModulo(
      modulo: Modulo.area,
      textoAccion: 'Agregar',
      onCargar: _agregar,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: TextField(
              controller: _busqueda,
              onChanged: (_) => setState(() {}),
              textInputAction: TextInputAction.search,
              autocorrect: false,
              decoration: InputDecoration(
                labelText: 'Nombre Área',
                hintText: '[NOMBRE ÁREA]',
                prefixIcon: const Icon(Icons.search),
                suffixIcon: _busqueda.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'Borrar búsqueda',
                        icon: const Icon(Icons.close),
                        onPressed: () => setState(_busqueda.clear),
                      ),
              ),
            ),
          ),
          Expanded(child: RefreshIndicator(onRefresh: _actualizar, child: _lista(context))),
        ],
      ),
    );
  }

  Widget _lista(BuildContext context) {
    final tema = Theme.of(context);
    return FutureBuilder<List<Area>>(
      future: _areas,
      builder: (context, snapshot) {
        if (snapshot.hasError) return Desplazable(child: EstadoCarga.error(snapshot.error.toString(), onReintentar: _recargar));
        final todas = snapshot.data;
        if (todas == null) return Desplazable(child: const EstadoCarga.cargando('Cargando áreas…'));
        if (todas.isEmpty) return Desplazable(child: const EstadoCarga.vacio('Todavía no hay áreas. Agregá la primera con el botón Agregar.'));

        final texto = _sinAcentos(_busqueda.text.trim().toLowerCase());
        final areas = texto.isEmpty
            ? todas
            : todas.where((a) => _sinAcentos(a.nombre.toLowerCase()).contains(texto)).toList();
        if (areas.isEmpty) return Desplazable(child: const EstadoCarga.vacio('No hay áreas que coincidan con la búsqueda.'));

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: Text(
                areas.length == 1 ? '1 área' : '${areas.length} áreas',
                style: tema.textTheme.labelLarge?.copyWith(color: tema.colorScheme.onSurfaceVariant),
              ),
            ),
            Expanded(
              child: ListView.separated(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 96),
                itemCount: areas.length,
                separatorBuilder: (_, _) => const SizedBox(height: 8),
                itemBuilder: (context, i) {
                  final a = areas[i];
                  return FilaResultado(
                    titulo: a.nombre,
                    subtitulo: '${_cantidad(a.cantidadPc, 'PC', 'PCs')} · '
                        '${_cantidad(a.cantidadMonitores, 'monitor', 'monitores')}',
                    onTap: () => _editar(a),
                    etiqueta: PopupMenuButton<_Accion>(
                      tooltip: 'Opciones de ${a.nombre}',
                      icon: const Icon(Icons.more_vert),
                      onSelected: (accion) => switch (accion) {
                        _Accion.editar => _editar(a),
                        _Accion.borrar => _borrar(a),
                      },
                      itemBuilder: (context) => [
                        const PopupMenuItem(
                          value: _Accion.editar,
                          child: ListTile(leading: Icon(Icons.edit_outlined), title: Text('Editar nombre')),
                        ),
                        PopupMenuItem(
                          value: _Accion.borrar,
                          child: ListTile(
                            leading: Icon(Icons.delete_outline, color: Theme.of(context).colorScheme.error),
                            title: Text('Borrar', style: TextStyle(color: Theme.of(context).colorScheme.error)),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        );
      },
    );
  }

  static String _cantidad(int? n, String uno, String varios) => '${n ?? 0} ${n == 1 ? uno : varios}';

  /// Para que "fiscalizacion" encuentre "Fiscalización".
  static String _sinAcentos(String s) => s
      .replaceAll(RegExp('[áà]'), 'a')
      .replaceAll(RegExp('[éè]'), 'e')
      .replaceAll(RegExp('[íì]'), 'i')
      .replaceAll(RegExp('[óò]'), 'o')
      .replaceAll(RegExp('[úùü]'), 'u');
}
