import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:robot_ucab_app/core/mqtt/mqtt_service.dart';
import 'package:robot_ucab_app/core/theme/cockpit_theme.dart';
import 'package:robot_ucab_app/features/auth/catalogo_pistas.dart';
import 'package:robot_ucab_app/features/auth/registro_usuarios.dart';
import 'package:robot_ucab_app/features/auth/escaneo_pista.dart';
import 'package:robot_ucab_app/features/auth/sesion_local.dart';
import 'package:robot_ucab_app/features/perfil/aprendizaje_ruta.dart';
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
  await t.ensureVisible(f);
  await t.pump(const Duration(milliseconds: 100));
  await t.tap(f);
  await t.pump();
  await t.pump(const Duration(milliseconds: 400));
}

/// Avanza la pantalla de escaneo hasta que [listo] se cumpla (o un máximo).
Future<void> _avanzarHasta(WidgetTester t, bool Function() listo) async {
  for (int i = 0; i < 900 && !listo(); i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

String _texto(WidgetTester t, String clave) =>
    t.widget<Text>(find.byKey(Key(clave))).data!;

/// Ningún control de parada permanente (fuera de alcance en la app).
void _sinParadaPermanente() {
  expect(find.textContaining('permanente'), findsNothing);
  expect(find.textContaining('Fijar parada'), findsNothing);
  expect(find.textContaining('8/8'), findsNothing);
  expect(find.textContaining('📌'), findsNothing);
}

void main() {
  setUpAll(_cargarFuentes);

  group('EscaneoPista · protocolo de 5 escaneos (P05)', () {
    test('ejecuta 1/5 → 5/5 en orden real, con las velocidades de P05', () {
      final EscaneoPista s = EscaneoPista(pistaId: 'P1', largoEstimadoM: 6.0);
      final List<String> estados = <String>[s.estadoCalibracion];
      final List<EtapaEscaneo> etapas = <EtapaEscaneo>[s.etapa];
      expect(s.etapa.titulo, 'Escaneo 1/5 · Muestreo base');
      expect(s.velocidadMs, EscaneoPista.velocidadLentaMs);
      expect(EscaneoPista.velocidadLentaMs, 0.228);
      expect(s.duracionEtapaS, closeTo(6.0 / 0.228, 1e-9));
      while (!s.completado) {
        s.avanzar(0.5);
        if (etapas.last != s.etapa) {
          etapas.add(s.etapa);
          estados.add(s.estadoCalibracion);
          if (!s.completado) {
            expect(s.velocidadMs, EscaneoPista.velocidadNormalMs);
            expect(s.duracionEtapaS, closeTo(s.largoM / 0.41, 1e-9));
          }
        }
      }
      expect(etapas, EtapaEscaneo.values);
      expect(estados, <String>[
        '1/5',
        '2/5',
        '3/5',
        '4/5',
        '5/5',
        '5/5 · Lista',
      ]);
      expect(
        <int>[for (final EtapaEscaneo e in etapas) e.numero],
        <int>[1, 2, 3, 4, 5, 5],
      );
      expect(s.etapa.titulo, 'Calibrada · Lista (5/5)');
      expect(s.tiemposEscaneoS.length, 5);
      s.dispose();
    });

    test(
      'consolida un segmento por viaje: 3/5 S1, 4/5 S1+S2, 5/5 S1+S2+S3',
      () {
        final EscaneoPista s = EscaneoPista(pistaId: 'P1', largoEstimadoM: 9.0);
        expect(
          s.analisisSegmentos,
          isEmpty,
          reason: 'sin segmentos antes del 2/5',
        );
        s.avanzar(s.duracionEtapaS + 0.01); // 1/5
        expect(s.analisisSegmentos, isEmpty);
        s.avanzar(s.duracionEtapaS + 0.01); // 2/5
        expect(s.puntosControlM, <double>[3.0, 6.0, 9.0]);
        expect(s.segmentosValidados, <bool>[false, false, false]);
        expect(s.segmentoEnCalibracion, 0);
        // Durante el 3/5 el robot recorre la ruta completa
        s.avanzar(s.duracionEtapaS * 0.8);
        expect(s.posicionM, greaterThan(6.0));
        s.avanzar(s.duracionEtapaS);
        expect(s.segmentosValidados, <bool>[true, false, false]);
        expect(s.segmentoEnCalibracion, 1);
        s.avanzar(s.duracionEtapaS + 0.01);
        expect(s.segmentosValidados, <bool>[true, true, false]);
        s.avanzar(s.duracionEtapaS + 0.01);
        expect(s.segmentosValidados, <bool>[true, true, true]);
        expect(s.completado, isTrue);
        expect(s.lecturasSegmento, <int>[3, 3, 3]);
        final MetricasPista m = s.metricas!;
        expect(m.completa, isTrue);
        expect(m.perfilesSeccion.length, 3);
        s.dispose();
      },
    );

    test('análisis de datos: longitud, tiempo, velocidad media, puntos y segmentos', () {
      final EscaneoPista s = EscaneoPista(pistaId: 'P1', largoEstimadoM: 6.0);
      s.completarTodo();
      // Escaneo 1: un punto cada 2 s (+ el final); Escaneo 2: cada 1 s.
      int puntos(double dur, double paso) =>
          (dur / paso).floor() + 1 + ((dur / paso) % 1 == 0 ? 0 : 1);
      expect(s.puntosEnEscaneo(1), puntos(6.0 / 0.228, 2));
      expect(s.puntosEnEscaneo(2), puntos(s.largoM / 0.41, 1));
      for (int k = 3; k <= 5; k++) {
        expect(s.puntosEnEscaneo(k), puntos(s.largoM / 0.41, 2));
      }
      expect(
        s.puntosMuestreados,
        <int>[1, 2, 3, 4, 5].map(s.puntosEnEscaneo).reduce((a, b) => a + b),
      );
      final double t = 6.0 / 0.228 + 4 * s.largoM / 0.41;
      expect(s.tiempoTotalS, closeTo(t, 1e-6));
      expect(s.distanciaRecorridaM, closeTo(6.0 + 4 * s.largoM, 1e-6));
      expect(s.velocidadMediaMs, closeTo(s.distanciaRecorridaM / t, 1e-9));
      final List<AnalisisSegmento> a = s.analisisSegmentos;
      expect(
        <String>[for (final AnalisisSegmento x in a) x.id],
        <String>['S1', 'S2', 'S3'],
      );
      expect(a[0].desdeM, 0.0);
      expect(a[0].hastaM, 2.0);
      expect(a[2].hastaM, closeTo(6.0, 0.01));
      for (final AnalisisSegmento x in a) {
        expect(x.verificado, isTrue);
        expect(x.pasadas, 4, reason: 'Escaneo 2 + 3 calibraciones');
        expect(x.desviacionCm, isNotNull);
        expect(x.consistenciaPct, inInclusiveRange(0, 100));
      }
      s.dispose();
    });

    test('regla P05: una ruta < 2,0 m no se subdivide (tramo único)', () {
      expect(puntosControlEscaneo(1.5), <double>[1.5]);
      expect(puntosControlEscaneo(2.0), <double>[0.67, 1.33, 2.0]);
      final EscaneoPista s = EscaneoPista(pistaId: 'P1', largoEstimadoM: 1.5);
      s.completarTodo();
      expect(s.tramoUnico, isTrue);
      expect(s.puntosControlM, <double>[1.5]);
      expect(s.segmentosValidados, <bool>[true]);
      expect(s.lecturasSegmento, <int>[3]);
      final CatalogoPistas c = CatalogoPistas();
      final PistaLocal p = c.agregarPista(nombre: 'Corta', longitudM: 1.5)!;
      expect(c.completarEscaneo(p.id, s.metricas!), isTrue);
      expect(c.porId(p.id)!.configurada, isTrue);
      s.dispose();
      c.dispose();
    });

    test(
      'pausa sin perder progreso y el catálogo conserva el escaneo en curso',
      () {
        final CatalogoPistas c = CatalogoPistas();
        final PistaLocal p = c.agregarPista(nombre: 'Lab', longitudM: 6.0)!;
        final EscaneoPista s = c.escaneoDe(p.id);
        expect(c.escaneoDe(p.id), same(s));
        expect(c.tieneEscaneoEnCurso(p.id), isFalse);
        s.avanzar(s.duracionEtapaS + 0.01); // 1/5 hecho
        s.avanzar(3);
        expect(c.tieneEscaneoEnCurso(p.id), isTrue);
        s.pausar(true);
        final double pos = s.posicionM;
        final double tt = s.tiempoTotalS;
        s.avanzar(10);
        expect(s.posicionM, pos);
        expect(s.tiempoTotalS, tt);
        expect(s.velocidadMs, 0);
        s.pausar(false);
        s.avanzar(1);
        expect(s.posicionM, greaterThan(pos));
        // Al completar se guarda y deja de estar en curso
        s.completarTodo();
        expect(c.completarEscaneo(p.id, s.metricas!), isTrue);
        expect(c.tieneEscaneoEnCurso(p.id), isFalse);
        expect(c.escaneoEnCurso(p.id), isNull);
        c.dispose();
      },
    );
  });

  for (final (String nombre, Size tamano) in <(String, Size)>[
    ('390×844', const Size(390, 844)),
    ('1280×840', const Size(1280, 840)),
  ]) {
    testWidgets(
      'UI $nombre: Pista nueva → escaneo 1/5…5/5 con análisis, pausa y Continuar escaneo',
      (WidgetTester t) async {
        final _Entorno e = await _montar(t, tamano);
        await _tocar(t, find.byKey(const Key('login-pistas')));
        await _tocar(t, find.byKey(const Key('pista-nueva')));
        await t.enterText(
          find.byKey(const Key('nueva-pista-nombre')),
          'Laboratorio 3',
        );
        await t.enterText(find.byKey(const Key('nueva-pista-largo')), '6.0');
        await _tocar(t, find.byKey(const Key('nueva-pista-crear')));
        final String id = e.catalogo.activaId!;
        final EscaneoPista s = e.catalogo.escaneoEnCurso(id)!;

        // Escaneo 1/5 con el panel de análisis
        expect(find.byKey(const Key('escaneo-analisis')), findsOneWidget);
        expect(find.byKey(const Key('escaneo-chip-1')), findsOneWidget);
        expect(find.byKey(const Key('escaneo-chip-5')), findsOneWidget);
        expect(find.byKey(const Key('escaneo-seg-pendientes')), findsOneWidget);
        expect(find.text('ESCANEO 1/5'), findsOneWidget);
        expect(t.takeException(), isNull);

        // Hasta el Escaneo 3/5: S1 en calibración
        await _avanzarHasta(t, () => s.etapa == EtapaEscaneo.viaje1);
        expect(find.text('ESCANEO 3/5'), findsOneWidget);
        expect(_texto(t, 'escaneo-seg-S1-rango'), '0,00–2,00 m');
        expect(_texto(t, 'escaneo-seg-S1-estado'), 'En calibración');
        expect(_texto(t, 'escaneo-seg-S2-estado'), 'Pendiente');
        expect(
          int.parse(
            t
                .widget<Text>(
                  find.descendant(
                    of: find.byKey(const Key('escaneo-kpi-puntos')),
                    matching: find.text(s.puntosMuestreados.toString()),
                  ),
                )
                .data!,
          ),
          s.puntosMuestreados,
        );

        // Pausa: no avanza
        await _tocar(t, find.byKey(const Key('escaneo-pausar')));
        expect(s.pausado, isTrue);
        final double pos = s.posicionM;
        await t.pump(const Duration(seconds: 2));
        expect(s.posicionM, pos);
        expect(find.text('Reanudar escaneo'), findsOneWidget);

        // Salir a medias: la pista queda pendiente y se retoma
        await _tocar(t, find.byKey(const Key('escaneo-salir')));
        expect(e.catalogo.activa!.configurada, isFalse);
        expect(e.catalogo.tieneEscaneoEnCurso(id), isTrue);
        await _tocar(t, find.byKey(const Key('login-abrir')));
        await _tocar(t, find.byKey(const Key('login-continuar-escaneo')));
        expect(e.catalogo.escaneoEnCurso(id), same(s));
        expect(s.etapa, EtapaEscaneo.viaje1, reason: 'conserva 1/5 y 2/5');
        expect(s.escaneosCompletados, 2);
        expect(s.posicionM, pos);
        expect(find.text('ESCANEO 3/5'), findsOneWidget);
        await _tocar(t, find.byKey(const Key('escaneo-pausar')));
        expect(s.pausado, isFalse);

        // 4/5: S1 verificado y S2 en calibración
        await _avanzarHasta(t, () => s.etapa == EtapaEscaneo.viaje2);
        expect(_texto(t, 'escaneo-seg-S1-estado'), 'Verificado');
        expect(_texto(t, 'escaneo-seg-S2-estado'), 'En calibración');
        expect(_texto(t, 'escaneo-seg-S3-estado'), 'Pendiente');
        expect(_texto(t, 'escaneo-seg-S1-datos'), contains('desviación'));

        // 5/5 → Calibrada · Lista
        await _avanzarHasta(t, () => s.completado);
        await t.pump();
        expect(find.text('CALIBRADA · LISTA (5/5)'), findsOneWidget);
        expect(find.text('5/5 · LISTA'), findsOneWidget);
        for (final String seg in <String>['S1', 'S2', 'S3']) {
          expect(_texto(t, 'escaneo-seg-$seg-estado'), 'Verificado');
        }
        expect(e.catalogo.porId(id)!.configurada, isTrue);
        expect(e.catalogo.porId(id)!.metricas!.puntosControlM, <double>[
          2.0,
          4.0,
          6.0,
        ]);
        _sinParadaPermanente();
        // Sin conexión: ninguna publicación MQTT real
        expect(e.servicio.conectado, isFalse);
        expect(e.servicio.ultimoComando, isNull);
        expect(t.takeException(), isNull);

        // La pista queda utilizable: el User inicia sesión con ella
        await _tocar(t, find.byKey(const Key('escaneo-listo')));
        await t.pumpAndSettle();
        if (find.byKey(const Key('login-usuario')).evaluate().isEmpty) {
          await _tocar(t, find.byKey(const Key('login-abrir')));
        }
        expect(find.byKey(const Key('login-pista-activa')), findsOneWidget);
        await t.enterText(find.byKey(const Key('login-usuario')), 'user');
        await t.enterText(find.byKey(const Key('login-clave')), 'user');
        await _tocar(t, find.byKey(const Key('login-entrar')));
        expect(e.sesion.activa, isTrue);
        _sinParadaPermanente();
        await _cerrar(t, e);
      },
    );
  }
}
