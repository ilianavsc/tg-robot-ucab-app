import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:robot_ucab_app/core/demo/pedidos_demo.dart';
import 'package:robot_ucab_app/core/mqtt/mqtt_service.dart';
import 'package:robot_ucab_app/core/operacion/capa3_operacional.dart';
import 'package:robot_ucab_app/core/theme/cockpit_theme.dart';
import 'package:robot_ucab_app/features/auth/catalogo_pistas.dart';
import 'package:robot_ucab_app/features/auth/registro_usuarios.dart';
import 'package:robot_ucab_app/features/auth/sesion_local.dart';
import 'package:robot_ucab_app/features/perfil/aprendizaje_ruta.dart';
import 'package:robot_ucab_app/features/telemetria/telemetria_screen.dart';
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

Future<void> _subir(WidgetTester t, Finder f) async {
  if (f.evaluate().isNotEmpty) return;
  await t.scrollUntilVisible(
    f,
    -250,
    scrollable: find.byType(Scrollable).first,
  );
}

String _rolBoton(WidgetTester t) =>
    t.widget<Text>(find.byKey(const Key('boton-perfil-rol'))).data!;

IconData _iconoBoton(WidgetTester t) =>
    t.widget<Icon>(find.byKey(const Key('boton-perfil-icono'))).icon!;

void main() {
  setUpAll(_cargarFuentes);

  group('Botón superior con el tipo de cuenta', () {
    for (final (String nombre, Size tamano) in <(String, Size)>[
      ('360×740', const Size(360, 740)),
      ('390×844', const Size(390, 844)),
      ('1280×840', const Size(1280, 840)),
    ]) {
      testWidgets('$nombre: muestra Admin / User y cambia al alternar rol', (
        WidgetTester t,
      ) async {
        final _Entorno e = await _montar(t, tamano);
        await _tocar(t, find.byKey(const Key('login-demo')));
        expect(_rolBoton(t), 'Admin');
        expect(_iconoBoton(t), Icons.admin_panel_settings_outlined);
        final Size sz = t.getSize(find.byKey(const Key('boton-perfil')));
        expect(sz.height, greaterThanOrEqualTo(44));
        expect(sz.width, greaterThanOrEqualTo(44));
        e.sesion.cambiarCuentaDemo(admin: false);
        await t.pump();
        expect(_rolBoton(t), 'User');
        expect(_iconoBoton(t), Icons.person);
        // Sigue abriendo el Perfil (y el cambio de rol)
        await _tocar(t, find.byKey(const Key('boton-perfil')));
        expect(find.text('PERFIL · USER'), findsOneWidget);
        expect(find.byKey(const Key('perfil-demo-admin')), findsOneWidget);
        expect(t.takeException(), isNull);
        await _cerrar(t, e);
      });
    }

    testWidgets('fuera de la Demo el User también ve su tipo de cuenta', (
      WidgetTester t,
    ) async {
      final _Entorno e = await _montar(t, const Size(390, 844));
      await _tocar(t, find.byKey(const Key('login-abrir')));
      await t.enterText(find.byKey(const Key('login-usuario')), 'user');
      await t.enterText(find.byKey(const Key('login-clave')), 'user');
      await _tocar(t, find.byKey(const Key('login-entrar')));
      expect(_rolBoton(t), 'User');
      expect(find.byType(BotonRolPerfil), findsOneWidget);
      expect(t.takeException(), isNull);
      await _cerrar(t, e);
    });
  });

  group('Demo detenida en 0,00 m hasta un viaje autorizado', () {
    test('al iniciar la Demo el robot queda en base y no se mueve solo', () {
      final MqttService s = MqttService();
      s.iniciarSimulacion(longitudM: largoPistaCM);
      expect(s.pista!.enBase, isTrue);
      for (int i = 0; i < 5; i++) {
        s.debugEmitirPasoDemo(); // 10 s de reloj simulado
        expect(s.pista!.posicionM, 0.0);
        expect(s.pista!.velocidad, 0.0);
        expect(s.pista!.enBase, isTrue);
      }
      // Telemetría viva pero en reposo
      expect(s.ultimoEstado!.numero, greaterThan(0));
      expect(s.ultimoEstado!.vIzq, 0.0);
      expect(s.ultimoEstado!.vDer, 0.0);
      expect(s.ultimoUltrasonido!.frenteCm, 150);
      s.detenerSimulacion();
      s.dispose();
    });

    test('órdenes de movimiento sin viaje autorizado no mueven el robot', () {
      final MqttService s = MqttService();
      s.iniciarSimulacion(longitudM: largoPistaCM);
      for (final String cmd in <String>['auto', 'adelante', 'derecha']) {
        expect(s.publicarOrden(cmd), isTrue);
        s.debugEmitirPasoDemo();
        expect(s.pista!.posicionM, 0.0, reason: cmd);
      }
      // Pedido despachado: ahora sí avanza
      s.solicitarPedidoDemo(estacion: 1);
      s.debugEmitirPasoDemo();
      expect(s.pista!.posicionM, 0.0, reason: 'pendiente de aprobación');
      expect(s.aprobarPedidoDemo(), isNull);
      s.debugEmitirPasoDemo();
      expect(s.pista!.posicionM, greaterThan(0));
      for (int i = 0; i < 20 && s.pedidoDemo!.estado.activo; i++) {
        s.debugEmitirPasoDemo();
      }
      expect(s.pedidoDemo!.estado, EstadoPedidoDemo.entregado);
      final double fin = s.pista!.posicionM;
      // Tras la entrega sigue detenido
      for (int i = 0; i < 3; i++) {
        s.debugEmitirPasoDemo();
        expect(s.pista!.posicionM, closeTo(fin, 1e-9));
      }
      s.publicarOrden('auto');
      s.debugEmitirPasoDemo();
      expect(s.pista!.posicionM, closeTo(fin, 1e-9));
      s.detenerSimulacion();
      s.dispose();
    });

    for (final (String nombre, Size tamano) in <(String, Size)>[
      ('390×844', const Size(390, 844)),
      ('1280×840', const Size(1280, 840)),
    ]) {
      testWidgets('UI $nombre: el mapa muestra EN BASE en 0,00 m sin moverse', (
        WidgetTester t,
      ) async {
        final _Entorno e = await _montar(t, tamano);
        await _tocar(t, find.byKey(const Key('login-demo')));
        // Varios segundos de reloj real de la Demo
        for (int i = 0; i < 12; i++) {
          await t.pump(const Duration(milliseconds: 250));
        }
        e.servicio.debugEmitirPasoDemo();
        await t.pump();
        expect(e.servicio.pista!.posicionM, 0.0);
        expect(find.text('EN BASE'), findsOneWidget);
        expect(find.text('EN MARCHA'), findsNothing);
        expect(find.textContaining('0,00 / 6,0 m'), findsOneWidget);
        expect(t.takeException(), isNull);
        await _cerrar(t, e);
      });
    }
  });

  group('Envío con carga y confirmación del receptor (Pista C)', () {
    test('fuera de la Demo no se pueden crear envíos', () {
      final MqttService s = MqttService();
      expect(
        s.solicitarEnvioDemo(carga: cargasEnvioDemo[1], emisorAdmin: true),
        isFalse,
      );
      s.dispose();
    });

    test('opciones de carga: Sin carga + 3 cargas básicas', () {
      expect(cargasEnvioDemo.length, greaterThanOrEqualTo(4));
      expect(cargasEnvioDemo.first.nombre, 'Sin carga');
      expect(cargasEnvioDemo.first.conCarga, isFalse);
      expect(
        cargasEnvioDemo.map((CargaEnvioDemo c) => c.nombre),
        containsAll(<String>[
          'Componentes electrónicos',
          'Cables / Protoboard',
          'Herramientas / Multímetro',
        ]),
      );
    });

    test(
      'servicio: espera al receptor sin moverse y solo arranca al confirmar',
      () {
        final MqttService s = MqttService();
        s.iniciarSimulacion(longitudM: largoPistaCM);
        s.debugEmitirPasoDemo(); // la Demo ya estaba en marcha
        expect(
          s.solicitarEnvioDemo(carga: cargasEnvioDemo[2], emisorAdmin: true),
          isTrue,
        );
        expect(s.pedidoDemo!.estado, EstadoPedidoDemo.esperandoReceptor);
        expect(s.pista!.posicionM, 0.0);
        for (int i = 0; i < 3; i++) {
          s.debugEmitirPasoDemo();
          expect(s.pista!.posicionM, 0.0, reason: 'no arranca sin confirmar');
        }
        expect(s.capa3.estadoPedido, EstadoPedidoOperacional.sinPedido);
        // Un solo viaje activo
        expect(s.solicitarPedidoDemo(), isFalse);
        // El emisor (Admin) no puede confirmar su propio envío
        expect(s.confirmarEnvioDemo(porAdmin: true), isNotNull);
        expect(s.pista!.posicionM, 0.0);
        // El receptor (User) confirma: arranca hacia la META
        expect(s.confirmarEnvioDemo(porAdmin: false), isNull);
        expect(s.pedidoDemo!.estado, EstadoPedidoDemo.enCamino);
        expect(s.capa3.pedidoActivo!.componente, 'Cables / Protoboard');
        double previa = 0;
        final Set<double> pasos = <double>{};
        for (int i = 0; i < 30 && s.pedidoDemo!.estado.activo; i++) {
          s.debugEmitirPasoDemo();
          expect(s.pista!.posicionM, greaterThanOrEqualTo(previa - 1e-9));
          previa = s.pista!.posicionM;
          for (final double pc in <double>[2, 4]) {
            if (previa >= pc) pasos.add(pc);
          }
        }
        expect(pasos, <double>{2, 4}, reason: 'pasa por PC1 y PC2');
        expect(s.pedidoDemo!.estado, EstadoPedidoDemo.entregado);
        expect(s.pista!.posicionM, closeTo(6.0, 0.05));
        _sinMqtt(s);
        s.detenerSimulacion();
        expect(s.pedidoDemo, isNull);
        s.dispose();
      },
    );

    for (final (String nombre, Size tamano) in <(String, Size)>[
      ('390×844', const Size(390, 844)),
      ('1280×840', const Size(1280, 840)),
    ]) {
      testWidgets(
        'UI $nombre: Admin elige carga → espera → User confirma → En camino → Entregado',
        (WidgetTester t) async {
          final _Entorno e = await _montar(t, tamano);
          final MqttService s = e.servicio;
          await _tocar(t, find.byKey(const Key('login-demo')));

          // Carga obligatoria: 4 opciones y botón bloqueado sin elegir
          for (int i = 0; i < 4; i++) {
            expect(find.byKey(Key('envio-carga-$i')), findsOneWidget);
          }
          expect(find.text('Sin carga'), findsOneWidget);
          final Finder iniciar = find.byKey(const Key('iniciar-recorrido'));
          await t.ensureVisible(iniciar);
          expect(t.widget<FilledButton>(iniciar).onPressed, isNull);
          expect(
            t.getSize(find.byKey(const Key('envio-carga-1'))).height,
            greaterThanOrEqualTo(44),
          );
          await _tocar(t, find.byKey(const Key('envio-carga-1')));
          expect(t.widget<FilledButton>(iniciar).onPressed, isNotNull);
          expect(t.getSize(iniciar).height, greaterThanOrEqualTo(44));

          // Iniciar: el robot NO arranca, espera al receptor
          await _tocar(t, iniciar);
          expect(
            await _estado(t, prefijo: 'envio'),
            'ESPERANDO CONFIRMACIÓN DEL RECEPTOR',
          );
          expect(s.pedidoDemo!.componente, 'Componentes electrónicos');
          expect(find.byKey(const Key('envio-aviso-receptor')), findsOneWidget);
          expect(find.byKey(const Key('envio-confirmar')), findsNothing);
          s.debugEmitirPasoDemo();
          await t.pump(const Duration(milliseconds: 50));
          expect(s.pista!.posicionM, 0.0);
          // La tarjeta de pedidos no permite otro viaje
          await _subir(t, find.byKey(const Key('pedido-demo-ocupado')));
          expect(find.byKey(const Key('pedido-demo-ocupado')), findsOneWidget);
          expect(t.takeException(), isNull);

          // Cambio al receptor (User)
          await _tocar(t, find.byKey(const Key('envio-cambiar-rol')));
          expect(e.sesion.rol, RolUsuario.operador);
          expect(_rolBoton(t), 'User');
          await _subir(t, find.byKey(const Key('pedido-demo-aviso-pendiente')));
          expect(
            find.text('1 envío esperando tu confirmación de recepción'),
            findsOneWidget,
          );
          await t.scrollUntilVisible(
            find.byKey(const Key('envio-confirmar')),
            250,
            scrollable: find.byType(Scrollable).first,
          );
          expect(find.byKey(const Key('envio-receptor')), findsOneWidget);
          expect(find.byKey(const Key('envio-cancelar')), findsOneWidget);
          expect(
            t.getSize(find.byKey(const Key('envio-confirmar'))).height,
            greaterThanOrEqualTo(44),
          );
          expect(t.takeException(), isNull);

          // Confirmar: arranca con la carga en curso
          await _tocar(t, find.byKey(const Key('envio-confirmar')));
          expect(await _estado(t, prefijo: 'envio'), 'EN CAMINO');
          expect(
            find.text('En camino con: Componentes electrónicos.'),
            findsOneWidget,
          );
          await _avanzarHasta(t, s, EstadoPedidoDemo.entregado);
          expect(await _estado(t, prefijo: 'envio'), 'ENTREGADO');
          expect(s.pista!.posicionM, closeTo(6.0, 0.05));
          // El Admin (emisor) también lo ve entregado
          e.sesion.cambiarCuentaDemo(admin: true);
          await t.pump();
          expect(await _estado(t, prefijo: 'envio'), 'ENTREGADO');
          expect(find.byKey(const Key('envio-nuevo')), findsOneWidget);
          _sinMqtt(s);
          expect(t.takeException(), isNull);
          await _cerrar(t, e);
        },
      );
    }

    testWidgets(
      'el receptor puede cancelar: el robot no sale y se libera el flujo',
      (WidgetTester t) async {
        final _Entorno e = await _montar(t, const Size(390, 844));
        final MqttService s = e.servicio;
        await _tocar(t, find.byKey(const Key('login-demo')));
        // Envía el User (Demo) sin carga; recibe el Admin
        e.sesion.cambiarCuentaDemo(admin: false);
        await t.pump();
        await _tocar(t, find.byKey(const Key('envio-carga-0')));
        await _tocar(t, find.byKey(const Key('iniciar-recorrido')));
        expect(s.pedidoDemo!.conCarga, isFalse);
        expect(s.pedidoDemo!.emisorAdmin, isFalse);
        await _tocar(t, find.byKey(const Key('envio-cambiar-rol')));
        expect(e.sesion.rol, RolUsuario.administrador);
        await t.scrollUntilVisible(
          find.byKey(const Key('envio-cancelar')),
          250,
          scrollable: find.byType(Scrollable).first,
        );
        await _tocar(t, find.byKey(const Key('envio-cancelar')));
        expect(await _estado(t, prefijo: 'envio'), 'CANCELADO');
        s.debugEmitirPasoDemo();
        expect(s.pista!.posicionM, 0.0);
        expect(s.puedeSolicitarPedidoDemo, isTrue);
        await t.scrollUntilVisible(
          find.byKey(const Key('envio-nuevo')),
          250,
          scrollable: find.byType(Scrollable).first,
        );
        await _tocar(t, find.byKey(const Key('envio-nuevo')));
        expect(s.pedidoDemo, isNull);
        expect(
          t
              .widget<FilledButton>(find.byKey(const Key('iniciar-recorrido')))
              .onPressed,
          isNull,
          reason: 'hay que volver a elegir la carga',
        );
        _sinMqtt(s);
        expect(t.takeException(), isNull);
        await _cerrar(t, e);
      },
    );
  });
}
