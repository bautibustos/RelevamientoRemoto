import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

import 'package:inventario_frontend/api/api_client.dart';
import 'package:inventario_frontend/api/api_demo.dart';
import 'package:inventario_frontend/main.dart';
import 'package:inventario_frontend/models/situacion.dart';

/// Abre la app contra la API de demo. Devuelve los pedidos que se hicieron.
Future<List<http.BaseRequest>> _abrir(WidgetTester tester, {Size tamano = const Size(390, 844)}) async {
  tester.view.physicalSize = tamano;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final pedidos = <http.BaseRequest>[];
  final demo = clienteDemo(demora: Duration.zero);
  final cliente = MockClient((req) async {
    pedidos.add(req);
    // MockClient entrega un pedido ya cerrado: se arma una copia para pasárselo a la demo
    final copia = http.Request(req.method, req.url)
      ..headers.addAll(req.headers)
      ..bodyBytes = req.bodyBytes;
    return http.Response.fromStream(await demo.send(copia));
  });
  await tester.pumpWidget(InventarioApp(api: ApiClient(baseUrl: 'http://demo/api/v1', client: cliente)));
  await tester.pumpAndSettle();
  return pedidos;
}

Future<void> _irA(WidgetTester tester, String modulo) async {
  await tester.tap(find.byTooltip('Abrir menú de módulos'));
  await tester.pumpAndSettle();
  await tester.tap(find.text(modulo));
  await tester.pumpAndSettle();
}

Future<void> _verEnDetalle(WidgetTester tester, Finder f) async {
  await tester.dragUntilVisible(f, find.byType(ListView).last, const Offset(0, -150));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('El detalle de la PC muestra los monitores conectados', (tester) async {
    await _abrir(tester);
    await tester.tap(find.text('[EQUIPO 01]'));
    await tester.pumpAndSettle();
    await _verEnDetalle(tester, find.text('MONITORES'));
    expect(find.textContaining('[MARCA] [MODELO A] · S/N [SERIE 1]'), findsOneWidget);
    expect(find.textContaining('[MARCA] [MODELO B]'), findsOneWidget);
  });

  testWidgets('Una PC sin monitores lo dice en el detalle', (tester) async {
    await _abrir(tester);
    await tester.tap(find.text('[EQUIPO 02]'));
    await tester.pumpAndSettle();
    expect(find.text('Sin monitores conectados'), findsOneWidget);
  });

  testWidgets('Probar conexión muestra el resultado del ping y de WMI por separado', (tester) async {
    final pedidos = await _abrir(tester);
    await tester.tap(find.text('[EQUIPO 04]')); // en la demo responde al ping pero no a WMI
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(OutlinedButton, 'Probar conexión'));
    await tester.pumpAndSettle();
    expect(pedidos.where((r) => r.method == 'POST' && r.url.path.endsWith('/pc/4/probar')), hasLength(1));
    expect(find.text('El equipo no se puede relevar'), findsOneWidget);
    expect(find.text('Respondió al ping.'), findsOneWidget);
    expect(find.text('El servidor RPC no está disponible.'), findsOneWidget);
  });

  testWidgets('Si el ping falla, la prueba no intenta WMI', (tester) async {
    await _abrir(tester);
    await tester.tap(find.text('[EQUIPO 03]')); // sin respuesta
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(OutlinedButton, 'Probar conexión'));
    await tester.pumpAndSettle();
    expect(find.text('No responde al ping.'), findsOneWidget);
    expect(find.text('No se probó (falló el ping).'), findsOneWidget);
  });

  testWidgets('Borrar una PC pide confirmación y la saca de la lista', (tester) async {
    final pedidos = await _abrir(tester);
    await tester.tap(find.text('[EQUIPO 01]'));
    await tester.pumpAndSettle();
    final borrar = find.widgetWithText(TextButton, 'Borrar PC');
    await _verEnDetalle(tester, borrar);
    await tester.tap(borrar);
    await tester.pumpAndSettle();
    expect(find.text('¿Borrar [EQUIPO 01]?'), findsOneWidget);

    // cancelar no borra nada
    await tester.tap(find.text('Cancelar'));
    await tester.pumpAndSettle();
    expect(pedidos.where((r) => r.method == 'DELETE'), isEmpty);

    await tester.tap(borrar);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Borrar'));
    await tester.pumpAndSettle();
    expect(pedidos.where((r) => r.method == 'DELETE' && r.url.path.endsWith('/pc/1')), hasLength(1));
    expect(find.text('PC [EQUIPO 01] borrada'), findsOneWidget);
    expect(find.text('[EQUIPO 01]'), findsNothing); // la hoja se cerró y la lista se refrescó

    // sus monitores siguen cargados, ahora sin PC
    await _irA(tester, 'Monitor');
    await tester.tap(find.text('[MARCA] [MODELO A]'));
    await tester.pumpAndSettle();
    expect(find.text('Sin PC'), findsOneWidget);
  });

  testWidgets('El detalle del monitor muestra la PC conectada y la abre', (tester) async {
    await _abrir(tester);
    await _irA(tester, 'Monitor');
    await tester.tap(find.text('[MARCA] [MODELO A]'));
    await tester.pumpAndSettle();
    expect(find.text('PC CONECTADA'), findsOneWidget);
    expect(find.text('Tocá para ver el detalle de la PC'), findsOneWidget);
    await tester.tap(find.text('[EQUIPO 01]'));
    await tester.pumpAndSettle();
    // ahora está abierto el detalle de la PC, con su botón de relevar
    expect(find.widgetWithText(OutlinedButton, 'Volver a relevar'), findsOneWidget);
    expect(find.text('Relevada'), findsOneWidget);
  });

  testWidgets('Editar un monitor: se puede desconectar de la PC', (tester) async {
    final pedidos = await _abrir(tester);
    await _irA(tester, 'Monitor');
    await tester.tap(find.text('[MARCA] [MODELO A]'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(OutlinedButton, 'Editar'));
    await tester.pumpAndSettle();
    expect(find.text('Editar monitor'), findsOneWidget);
    expect(find.widgetWithText(TextFormField, '[MODELO A]'), findsOneWidget); // viene completo

    await tester.enterText(find.widgetWithText(TextFormField, 'PC conectada (opcional)'), '');
    await tester.pump();
    await tester.tap(find.text('Guardar'));
    await tester.pumpAndSettle();

    expect(pedidos.where((r) => r.method == 'PATCH' && r.url.path.endsWith('/monitores/1')), hasLength(1));
    expect(find.text('Sin PC · [ÁREA 1] · Piso 1'), findsOneWidget); // la lista se actualizó
  });

  testWidgets('Editar un área cambia su nombre en la lista', (tester) async {
    await _abrir(tester);
    await _irA(tester, 'Áreas');
    await tester.tap(find.text('[ÁREA 2]'));
    await tester.pumpAndSettle();
    expect(find.text('Editar área'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextFormField, 'Nombre Área'), '[ÁREA NUEVA]');
    await tester.tap(find.text('Guardar'));
    await tester.pumpAndSettle();
    expect(find.text('[ÁREA NUEVA]'), findsOneWidget);
    expect(find.text('[ÁREA 2]'), findsNothing);
  });

  testWidgets('Editar un área con el nombre de otra avisa que ya existe', (tester) async {
    await _abrir(tester);
    await _irA(tester, 'Áreas');
    await tester.tap(find.text('[ÁREA 2]'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextFormField, 'Nombre Área'), '[área 1]');
    await tester.tap(find.text('Guardar'));
    await tester.pumpAndSettle();
    expect(find.text('Ya existe un área con ese nombre.'), findsOneWidget);
  });

  testWidgets('Editar una PC: se puede pasar a Baja y la lista lo muestra', (tester) async {
    final pedidos = await _abrir(tester);
    await tester.tap(find.text('[EQUIPO 02]'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(OutlinedButton, 'Editar'));
    await tester.pumpAndSettle();
    // los nombres de la demo ("[EQUIPO 02]") no pasan la validación: se le pone uno válido
    await tester.enterText(find.widgetWithText(TextFormField, 'Nombre Equipo'), 'PC0002');

    final situacion = find.widgetWithText(DropdownButtonFormField<Situacion>, 'En uso');
    await _verEnDetalle(tester, situacion);
    await tester.tap(situacion);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Baja').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Guardar'));
    await tester.pumpAndSettle();

    final patch = pedidos.whereType<http.Request>().where((r) => r.method == 'PATCH').single;
    expect(jsonDecode(patch.body), {'nombre': 'PC0002', 'situacion': 'baja'}); // solo lo que cambió
    expect(find.text('Baja'), findsOneWidget); // etiqueta en la fila de la lista
  });

  testWidgets('Editar un monitor: se puede marcar Disponible', (tester) async {
    final pedidos = await _abrir(tester);
    await _irA(tester, 'Monitor');
    await tester.tap(find.text('[MARCA] [MODELO C]'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(OutlinedButton, 'Editar'));
    await tester.pumpAndSettle();

    final situacion = find.widgetWithText(DropdownButtonFormField<Situacion>, 'En uso');
    await _verEnDetalle(tester, situacion);
    await tester.tap(situacion);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Disponible').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Guardar'));
    await tester.pumpAndSettle();

    final patch = pedidos.whereType<http.Request>().where((r) => r.method == 'PATCH').single;
    expect((jsonDecode(patch.body) as Map)['situacion'], 'disponible');
    expect(find.text('Disponible'), findsOneWidget);
  });

  testWidgets('El menú del área permite editar el nombre', (tester) async {
    await _abrir(tester);
    await _irA(tester, 'Áreas');
    await tester.tap(find.byTooltip('Opciones de [ÁREA 2]'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Editar nombre'));
    await tester.pumpAndSettle();
    expect(find.text('Editar área'), findsOneWidget);
    expect(find.widgetWithText(TextFormField, '[ÁREA 2]'), findsOneWidget);
  });

  testWidgets('Un área con equipos no se borra: explica qué hacer', (tester) async {
    final pedidos = await _abrir(tester);
    await _irA(tester, 'Áreas');
    await tester.tap(find.byTooltip('Opciones de [ÁREA 1]'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Borrar'));
    await tester.pumpAndSettle();
    expect(find.text('No se puede borrar [ÁREA 1]'), findsOneWidget);
    expect(find.textContaining('Todavía tiene 3 PCs y 2 monitores.'), findsOneWidget);
    await tester.tap(find.text('Entendido'));
    await tester.pumpAndSettle();
    expect(pedidos.where((r) => r.method == 'DELETE'), isEmpty);
    expect(find.text('[ÁREA 1]'), findsOneWidget);
  });

  testWidgets('Borrar un área vacía pide confirmación y la saca de la lista', (tester) async {
    final pedidos = await _abrir(tester);
    await _irA(tester, 'Áreas');
    await tester.tap(find.text('Agregar'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextFormField, 'Nombre Área'), '[ÁREA VACÍA]');
    await tester.tap(find.text('Guardar'));
    await tester.pumpAndSettle();
    expect(find.text('[ÁREA VACÍA]'), findsOneWidget);

    await tester.tap(find.byTooltip('Opciones de [ÁREA VACÍA]'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Borrar'));
    await tester.pumpAndSettle();
    expect(find.text('¿Borrar [ÁREA VACÍA]?'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Borrar'));
    await tester.pumpAndSettle();
    expect(pedidos.where((r) => r.method == 'DELETE' && r.url.path.endsWith('/areas/3')), hasLength(1));
    expect(find.text('Área [ÁREA VACÍA] borrada'), findsOneWidget);
    expect(find.text('[ÁREA VACÍA]'), findsNothing);
  });

  for (final modulo in ['PC', 'Monitor', 'Áreas']) {
    testWidgets('Arrastrar la lista hacia abajo la actualiza ($modulo)', (tester) async {
      final pedidos = await _abrir(tester);
      if (modulo != 'PC') await _irA(tester, modulo);
      final ruta = {'PC': '/pc', 'Monitor': '/monitores', 'Áreas': '/areas'}[modulo]!;
      int consultas() => pedidos.where((r) => r.method == 'GET' && r.url.path.endsWith(ruta)).length;
      final antes = consultas();
      await tester.fling(find.byType(ListView).first, const Offset(0, 400), 1000);
      await tester.pumpAndSettle();
      expect(consultas(), antes + 1);
    });
  }

  testWidgets('En escritorio el botón Cargar queda junto a la lista, no en el borde de la ventana', (tester) async {
    await _abrir(tester, tamano: const Size(1400, 900));
    final boton = tester.getRect(find.byType(FloatingActionButton));
    final lista = tester.getRect(find.byType(ListView).first);
    expect(boton.right, closeTo(lista.right - 16, 1)); // alineado con las filas (margen de 16)
    expect(boton.right, lessThan(1000));
  });

  testWidgets('Cargar PC sin red: formulario de edición en blanco, con lo ya escrito', (tester) async {
    final pedidos = await _abrir(tester);
    await tester.tap(find.byType(FloatingActionButton));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextFormField, 'Piso'), '4');
    await tester.enterText(find.widgetWithText(TextFormField, 'Nombre Equipo'), 'ws-sinred');
    await tester.tap(find.text('Cargar PC sin red'));
    await tester.pumpAndSettle();

    // mismo formulario que Editar PC, sin hardware y con la ubicación ya escrita
    expect(find.text('Cargar PC sin red'), findsOneWidget);
    expect(find.text('Hardware'), findsOneWidget);
    expect(find.widgetWithText(TextFormField, 'WS-SINRED'), findsOneWidget);
    expect(find.widgetWithText(TextFormField, '4'), findsOneWidget);
    expect(find.text('Modificado'), findsNothing);

    // sin área no se puede guardar
    await tester.tap(find.text('Guardar'));
    await tester.pumpAndSettle();
    expect(find.text('Elegí un área.'), findsOneWidget);

    await tester.tap(find.byType(DropdownButtonFormField<int>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('[ÁREA 2]').last);
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextFormField, 'Sistema operativo'), '[SO]');
    await _verEnDetalle(tester, find.text('Agregar módulo'));
    expect(find.text('Sin módulos'), findsOneWidget);
    await tester.tap(find.text('Agregar módulo'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextFormField, 'Módulo 1 · GB'), '8');
    await tester.tap(find.text('Guardar'));
    await tester.pumpAndSettle();

    final alta = pedidos.where((r) => r.method == 'POST' && r.url.path.endsWith('/pc/manual')).toList();
    expect(alta, hasLength(1));
    expect(pedidos.where((r) => r.method == 'POST' && r.url.path.endsWith('/pc')), isEmpty); // no hizo ping
    final body = jsonDecode((alta.single as http.Request).body) as Map<String, dynamic>;
    expect(body['nombre'], 'WS-SINRED');
    expect(body['area_id'], 2);
    expect(body['piso'], '4');
    expect(body['so'], '[SO]');
    expect(body['memorias'], [{'capacidad_gb': 8.0, 'mhz': null}]);

    // vuelve a la lista, que ya muestra la PC nueva
    expect(find.text('WS-SINRED'), findsOneWidget);
    expect(find.text('Cargar PC'), findsNothing);
  });

  testWidgets('En el celular el botón Cargar sigue abajo a la derecha', (tester) async {
    await _abrir(tester);
    final boton = tester.getRect(find.byType(FloatingActionButton));
    expect(boton.right, closeTo(390 - 16, 1));
  });
}
