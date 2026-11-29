import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:robot_ucab_app/core/demo/pedidos_demo.dart';
import 'package:robot_ucab_app/core/demo/simulacion_pista.dart';
import 'package:robot_ucab_app/core/mqtt/mqtt_service.dart';
import 'package:robot_ucab_app/core/operacion/capa3_operacional.dart';
import 'package:robot_ucab_app/core/theme/cockpit_theme.dart';
import 'package:robot_ucab_app/features/auth/catalogo_pistas.dart';
import 'package:robot_ucab_app/features/auth/registro_usuarios.dart';
import 'package:robot_ucab_app/features/auth/sesion_local.dart';
import 'package:robot_ucab_app/features/perfil/aprendizaje_ruta.dart';
import 'package:robot_ucab_app/features/perfil/pantalla_perfil.dart';
import 'package:robot_ucab_app/main.dart' show PuertaAcceso;

Future<void> _cargarFuentes() async {
  Future<ByteData> f(String ruta) async =>
      ByteData.sublistView(await File(ruta).readAsBytes());
  final FontLoader inter = FontLoader('Inter')
    ..addFont(f('assets/fonts/Inter-Regular.otf'))
    ..addFont(f('assets/fonts/Inter-SemiBold.otf'))
    ..addFont(f('assets/fonts/Inter-Bold.otf'));
  final FontLoader mono = FontLoader('JetBrainsMono')
    ..addFont(f('assets/fonts/JetBrainsMono-Regular.ttf'))
    ..addFont(f('assets/fonts/JetBrainsMono-Medium.ttf'))
    ..addFont(f('assets/fonts/JetBrainsMono-SemiBold.ttf'))
    ..addFont(f('assets/fonts/JetBrainsMono-Bold.ttf'));
  await inter.load();
  await mono.load();
}

class _Entorno {
  _Entorno(this.servicio, this.sesion, this.catalogo);
  final MqttService servicio;
  final SesionLocal sesion;
  final CatalogoPistas catalogo;
}

Future<_Entorno> _montar(WidgetTester t, Size tamano) async {
  t.view.physicalSize = tamano * 2;
  t.view.devicePixelRatio = 2;
  addTearDown(t.view.reset);
  final MqttService servicio = MqttService();
  final SesionLocal sesion = SesionLocal();
  final CatalogoPistas catalogo = CatalogoPistas();
  await t.pumpWidget(
    MultiProvider(
      providers: <ChangeNotifierProvider<ChangeNotifier>>[
        ChangeNotifierProvider<MqttService>.value(value: servicio),
        ChangeNotifierProvider<SesionLocal>.value(value: sesion),
        ChangeNotifierProvider<CatalogoPistas>.value(value: catalogo),
        ChangeNotifierProvider<RegistroUsuarios>(
          create: (_) => RegistroUsuarios(),
        ),
        ChangeNotifierProvider<AprendizajeRuta>(
          create: (_) => AprendizajeRuta(),
        ),
      ],
      child: MaterialApp(
        theme: buildCockpitTheme(),
        home: const PuertaAcceso(),
      ),
    ),
  );
  await t.pump(const Duration(milliseconds: 100));
  return _Entorno(servicio, sesion, catalogo);
}

Future<void> _cerrar(WidgetTester t, _Entorno e) async {
  await t.pump(const Duration(milliseconds: 400));
  await t.pumpWidget(const SizedBox());
  e.servicio.dispose();
  e.sesion.dispose();
  e.catalogo.dispose();
}

Future<void> _tocar(WidgetTester t, Finder f) async {
  if (f.evaluate().isEmpty) {
    await t.scrollUntilVisible(
      f,
      250,
      scrollable: find.byType(Scrollable).first,
    );
  }
  await t.ensureVisible(f);
  await t.pump(const Duration(milliseconds: 100));
  await t.tap(f);
  await t.pump();
  await t.pump(const Duration(milliseconds: 300));
}

Future<String> _estado(WidgetTester t, {String prefijo = 'pedido-demo'}) async {
  final Finder clave = find.byKey(Key('$prefijo-estado'));
  for (final double delta in <double>[-250, 250]) {
    if (clave.evaluate().isNotEmpty) break;
    try {
      await t.scrollUntilVisible(
        clave,
        delta,
        scrollable: find.byType(Scrollable).first,
        maxScrolls: 20,
      );
    } on StateError {
      // sigue con el otro sentido
    } on TestFailure {
      // sigue con el otro sentido
    }
  }
  final Finder pill = find.descendant(of: clave, matching: find.byType(Text));
  return t.widget<Text>(pill.first).data!;
}

/// Ninguna acción de pedido de la Demo pasó por MQTT.
void _sinMqtt(MqttService s) {
  expect(s.conexion, EstadoConexion.desconectado);
  expect(s.ultimoTopicoCapa3, isNull, reason: 'sin publicaciones Capa 3');
  expect(s.ultimoPayloadCapa3, isNull);
  expect(s.ultimoComando, isNull, reason: 'sin órdenes publicadas');
  expect(s.acksPendientes, 0);
  expect(s.secuenciaCapa3, 0);
}

/// Avanza la Demo (2 s por paso) hasta que el pedido quede en [meta].
Future<void> _avanzarHasta(
  WidgetTester t,
  MqttService s,
  EstadoPedidoDemo meta,
) async {
  for (int i = 0; i < 30 && s.pedidoDemo?.estado != meta; i++) {
    s.debugEmitirPasoDemo();
    await t.pump(const Duration(milliseconds: 50));
  }
  expect(s.pedidoDemo?.estado, meta);
}

void main() {
  setUpAll(_cargarFuentes);

  group('Pedidos simulados · MqttService (sin MQTT)', () {
    test('fuera de la Demo no se pueden crear pedidos simulados', () {
      final MqttService s = MqttService();
      expect(s.puedeSolicitarPedidoDemo, isFalse);
      expect(s.solicitarPedidoDemo(), isFalse);
      expect(s.pedidoDemo, isNull);
      expect(s.aprobarPedidoDemo(), isNotNull);
      s.dispose();
    });

    test('ciclo User → Admin aprueba → En camino → Entregado en Pista C', () {
      final MqttService s = MqttService();
      s.iniciarSimulacion(longitudM: largoPistaCM);
      expect(s.solicitarPedidoDemo(componente: 'Multímetro'), isTrue);
      expect(s.pedidoDemo!.estado, EstadoPedidoDemo.pendienteAprobacion);
      expect(s.pedidoDemoPendiente, isTrue);
      // Un solo pedido en curso a la vez
      expect(s.solicitarPedidoDemo(), isFalse);

      expect(s.aprobarPedidoDemo(), isNull);
      expect(s.pedidoDemo!.estado, EstadoPedidoDemo.enCamino);
      expect(s.capa3.estadoPedido, EstadoPedidoOperacional.enTransito);
      expect(s.capa3.pedidoActivo!.componente, 'Multímetro');
      // El robot sale del Cuarto de Componentes (0 m) hacia la META (6 m)
      expect(s.pista!.posicionM, 0.0);
      expect(s.pista!.destino, DestinoPista.laboratorio1);

      double previa = 0;
      for (int i = 0; i < 30 && s.pedidoDemo!.estado.activo; i++) {
        s.debugEmitirPasoDemo();
        expect(s.pista!.posicionM, greaterThanOrEqualTo(previa - 1e-9));
        previa = s.pista!.posicionM;
      }
      expect(s.pedidoDemo!.estado, EstadoPedidoDemo.entregado);
      expect(s.pista!.posicionM, closeTo(6.0, 0.05));
      expect(s.capa3.estadoPedido, EstadoPedidoOperacional.entregado);
      // Se queda en el destino
      s.debugEmitirPasoDemo();
      s.debugEmitirPasoDemo();
      expect(s.pista!.posicionM, closeTo(6.0, 0.05));
      _sinMqtt(s);

      // Nuevo pedido: cierra la entrega en Capa 3 y libera el flujo
      expect(s.puedeSolicitarPedidoDemo, isTrue);
      expect(s.descartarPedidoDemo(), isTrue);
      expect(s.capa3.estadoPedido, EstadoPedidoOperacional.sinPedido);
      expect(s.solicitarPedidoDemo(estacion: 1), isTrue);
      expect(s.pedidoDemo!.destinoM, 2.0);
      expect(s.pedidoDemo!.numero, 2);
      expect(s.aprobarPedidoDemo(), isNull);
      for (int i = 0; i < 30 && s.pedidoDemo!.estado.activo; i++) {
        s.debugEmitirPasoDemo();
      }
      expect(s.pedidoDemo!.estado, EstadoPedidoDemo.entregado);
      expect(s.pista!.posicionM, closeTo(2.0, 0.05));
      // Estación intermedia (PC2, 4 m)
      expect(s.descartarPedidoDemo(), isTrue);
      expect(s.solicitarPedidoDemo(estacion: 2), isTrue);
      expect(s.pedidoDemo!.etiquetaDestino, 'Estación 2 · PC2 (4,0 m)');
      expect(s.aprobarPedidoDemo(), isNull);
      expect(s.pista!.posicionM, 0.0, reason: 'sale del Cuarto (0 m)');
      for (int i = 0; i < 30 && s.pedidoDemo!.estado.activo; i++) {
        s.debugEmitirPasoDemo();
      }
      expect(s.pedidoDemo!.estado, EstadoPedidoDemo.entregado);
      expect(s.pista!.posicionM, closeTo(4.0, 0.05));
      _sinMqtt(s);
      s.detenerSimulacion();
      s.dispose();
    });

    test('Rechazar libera el flujo para una nueva solicitud', () {
      final MqttService s = MqttService();
      s.iniciarSimulacion(longitudM: largoPistaCM);
      s.solicitarPedidoDemo();
      expect(s.rechazarPedidoDemo(), isTrue);
      expect(s.pedidoDemo!.estado, EstadoPedidoDemo.rechazado);
      expect(s.rechazarPedidoDemo(), isFalse);
      expect(s.aprobarPedidoDemo(), isNotNull);
      expect(s.capa3.estadoPedido, EstadoPedidoOperacional.sinPedido);
      expect(s.puedeSolicitarPedidoDemo, isTrue);
      expect(s.solicitarPedidoDemo(), isTrue);
      expect(s.pedidoDemo!.estado, EstadoPedidoDemo.pendienteAprobacion);
      _sinMqtt(s);
      s.detenerSimulacion();
      s.dispose();
    });

    test(
      'una alerta de seguridad en camino cancela el pedido (no queda colgado)',
      () {
        final MqttService s = MqttService();
        s.iniciarSimulacion(longitudM: largoPistaCM);
        s.solicitarPedidoDemo();
        s.aprobarPedidoDemo();
        s.debugEmitirPasoDemo();
        s.dispararAlertaMpuDemo(AlertaMpu6050.impacto);
        s.debugEmitirPasoDemo();
        expect(s.pedidoDemo!.estado, EstadoPedidoDemo.canceladoSeguridad);
        expect(s.puedeSolicitarPedidoDemo, isTrue);
        s.detenerSimulacion();
        s.dispose();
      },
    );

    test('salir de la Demo o reiniciarla limpia por completo el pedido', () {
      final MqttService s = MqttService();
      s.iniciarSimulacion(longitudM: largoPistaCM);
      s.solicitarPedidoDemo();
      s.aprobarPedidoDemo();
      s.debugEmitirPasoDemo();
      s.reiniciarDemo();
      expect(s.simulando, isTrue);
      expect(s.pista!.lineal, isTrue);
      expect(s.pedidoDemo, isNull);
      expect(s.capa3.estadoPedido, EstadoPedidoOperacional.sinPedido);
      s.solicitarPedidoDemo();
      expect(s.pedidoDemo!.numero, 1, reason: 'numeración reiniciada');
      s.detenerSimulacion();
      expect(s.pedidoDemo, isNull);
      expect(s.puedeSolicitarPedidoDemo, isFalse);
      s.dispose();
    });
  });

  for (final (String nombre, Size tamano) in <(String, Size)>[
    ('390×844', const Size(390, 844)),
    ('1280×840', const Size(1280, 840)),
  ]) {
    testWidgets(
      'UI $nombre: User crea → cambio a Admin conserva → Admin aprueba → Entregado en ambos roles',
      (WidgetTester t) async {
        final _Entorno e = await _montar(t, tamano);
        final MqttService s = e.servicio;
        await _tocar(t, find.byKey(const Key('login-demo')));
        expect(e.sesion.rol, RolUsuario.administrador);

        // Admin sin solicitudes
        expect(find.byKey(const Key('pedido-demo')), findsOneWidget);
        expect(find.byKey(const Key('pedido-demo-vacio')), findsOneWidget);
        expect(find.byKey(const Key('pedido-demo-badge')), findsNothing);

        // → User (Demo) desde el interruptor del Perfil
        await _tocar(t, find.byKey(const Key('boton-perfil')));
        await _tocar(t, find.byKey(const Key('perfil-demo-admin')));
        expect(e.sesion.rol, RolUsuario.operador);
        await t.tap(find.byTooltip('Volver'));
        await t.pump();
        await t.pump(const Duration(milliseconds: 400));

        // 1) User crea la solicitud (componente + destino)
        expect(find.text('SOLICITAR PEDIDO'), findsOneWidget);
        expect(find.byKey(const Key('capa3-solicitar-pedido')), findsNothing);
        await _tocar(t, find.byKey(const Key('pedido-demo-componente-1')));
        // Las 3 estaciones de la Pista C (2, 4 y 6 m)
        expect(find.text('Estación 1 · PC1 (2,0 m)'), findsOneWidget);
        expect(find.text('Estación 2 · PC2 (4,0 m)'), findsOneWidget);
        expect(find.text('META · PC3 (6,0 m)'), findsOneWidget);
        await _tocar(t, find.byKey(const Key('pedido-demo-estacion-2')));
        for (final String k in <String>[
          'pedido-demo-solicitar',
          'pedido-demo-rapido',
        ]) {
          expect(
            t.getSize(find.byKey(Key(k))).height,
            greaterThanOrEqualTo(44),
          );
        }
        await _tocar(t, find.byKey(const Key('pedido-demo-solicitar')));
        expect(s.pedidoDemo!.componente, componentesDemo[1]);
        expect(s.pedidoDemo!.estacion, 2);
        expect(s.pedidoDemo!.destinoM, 4.0);
        expect(s.pedidoDemo!.solicitante, 'User (Demo)');
        expect(await _estado(t), 'PENDIENTE DE APROBACIÓN');
        expect(
          find.byKey(const Key('pedido-demo-aviso-admin')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('pedido-demo-aprobar')), findsNothing);
        expect(t.takeException(), isNull);

        // 2) Cambio a Admin: el pedido persiste con badge y acciones
        await _tocar(t, find.byKey(const Key('pedido-demo-cambiar-admin')));
        expect(e.sesion.rol, RolUsuario.administrador);
        expect(s.pedidoDemo!.numero, 1);
        expect(await _estado(t), 'PENDIENTE DE APROBACIÓN');
        expect(find.byKey(const Key('pedido-demo-badge')), findsOneWidget);
        await t.scrollUntilVisible(
          find.byKey(const Key('pedido-demo-aviso-pendiente')),
          -300,
          scrollable: find.byType(Scrollable).first,
        );
        expect(
          find.byKey(const Key('pedido-demo-aviso-pendiente')),
          findsOneWidget,
        );
        for (final String k in <String>[
          'pedido-demo-aprobar',
          'pedido-demo-rechazar',
        ]) {
          expect(find.byKey(Key(k)), findsOneWidget);
          expect(
            t.getSize(find.byKey(Key(k))).height,
            greaterThanOrEqualTo(44),
          );
        }
        expect(t.takeException(), isNull);

        // 3) Aprobar y despachar → En camino, el robot avanza en vivo
        await _tocar(t, find.byKey(const Key('pedido-demo-aprobar')));
        expect(await _estado(t), 'EN CAMINO');
        expect(find.byKey(const Key('pedido-demo-badge')), findsNothing);
        expect(find.byKey(const Key('pedido-demo-progreso')), findsOneWidget);
        s.debugEmitirPasoDemo();
        await t.pump(const Duration(milliseconds: 50));
        expect(s.pista!.posicionM, greaterThan(0));
        // Un único viaje activo: el Recorrido (envíos) queda bloqueado
        await t.scrollUntilVisible(
          find.byKey(const Key('envio-ocupado')),
          250,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.byKey(const Key('envio-ocupado')), findsOneWidget);
        expect(find.byKey(const Key('iniciar-recorrido')), findsNothing);
        expect(
          t.widget<Text>(find.byKey(const Key('pedido-demo-avance'))).data,
          contains('de 4,0 m'),
        );

        // El User también ve el estado en vivo
        e.sesion.cambiarCuentaDemo(admin: false);
        await t.pump();
        expect(await _estado(t), 'EN CAMINO');
        await _avanzarHasta(t, s, EstadoPedidoDemo.entregado);
        expect(await _estado(t), 'ENTREGADO');
        expect(s.pista!.posicionM, closeTo(4.0, 0.05));
        expect(find.byKey(const Key('pedido-demo-nuevo')), findsOneWidget);
        expect(find.byKey(const Key('pedido-demo-reiniciar')), findsOneWidget);
        // ... y el Admin también
        e.sesion.cambiarCuentaDemo(admin: true);
        await t.pump();
        expect(await _estado(t), 'ENTREGADO');
        expect(t.takeException(), isNull);

        // 4) Nuevo pedido
        e.sesion.cambiarCuentaDemo(admin: false);
        await t.pump();
        await _tocar(t, find.byKey(const Key('pedido-demo-nuevo')));
        expect(s.pedidoDemo, isNull);
        expect(find.byKey(const Key('pedido-demo-solicitar')), findsOneWidget);

        _sinMqtt(s);
        expect(t.takeException(), isNull);
        await _cerrar(t, e);
      },
    );

    testWidgets('UI $nombre: Admin rechaza y el User puede pedir de nuevo', (
      WidgetTester t,
    ) async {
      final _Entorno e = await _montar(t, tamano);
      final MqttService s = e.servicio;
      await _tocar(t, find.byKey(const Key('login-demo')));
      e.sesion.cambiarCuentaDemo(admin: false);
      await t.pump();
      await _tocar(t, find.byKey(const Key('pedido-demo-rapido')));
      expect(s.pedidoDemo!.estacion, 3);
      expect(s.pedidoDemo!.destinoM, 6.0);
      await _tocar(t, find.byKey(const Key('pedido-demo-cambiar-admin')));
      await _tocar(t, find.byKey(const Key('pedido-demo-rechazar')));
      expect(await _estado(t), 'RECHAZADO');
      expect(s.capa3.estadoPedido, EstadoPedidoOperacional.sinPedido);
      // Reiniciar la Demo limpiamente
      await _tocar(t, find.byKey(const Key('pedido-demo-reiniciar')));
      expect(s.pedidoDemo, isNull);
      expect(s.simulando, isTrue);
      e.sesion.cambiarCuentaDemo(admin: false);
      await t.pump();
      expect(find.byKey(const Key('pedido-demo-solicitar')), findsOneWidget);
      _sinMqtt(s);
      expect(t.takeException(), isNull);
      await _cerrar(t, e);
    });
  }

  testWidgets('cerrar sesión en la Demo borra el pedido simulado', (
    WidgetTester t,
  ) async {
    final _Entorno e = await _montar(t, const Size(390, 844));
    await _tocar(t, find.byKey(const Key('login-demo')));
    e.servicio.solicitarPedidoDemo();
    await _tocar(t, find.byKey(const Key('boton-perfil')));
    await t.scrollUntilVisible(
      find.byKey(const Key('perfil-cerrar')),
      300,
      scrollable: find
          .descendant(
            of: find.byType(PantallaPerfil),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await _tocar(t, find.byKey(const Key('perfil-cerrar')));
    expect(e.sesion.activa, isFalse);
    expect(e.servicio.simulando, isFalse);
    expect(e.servicio.pedidoDemo, isNull);
    await _cerrar(t, e);
  });

  testWidgets('fuera de la Demo no aparece el flujo de pedidos simulado', (
    WidgetTester t,
  ) async {
    final _Entorno e = await _montar(t, const Size(390, 844));
    await _tocar(t, find.byKey(const Key('login-abrir')));
    await t.enterText(find.byKey(const Key('login-usuario')), 'user');
    await t.enterText(find.byKey(const Key('login-clave')), 'user');
    await _tocar(t, find.byKey(const Key('login-entrar')));
    e.servicio.debugMarcarConectado();
    await t.pump();
    expect(find.byKey(const Key('pedido-demo')), findsNothing);
    await _cerrar(t, e);
  });
}
