import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:robot_ucab_app/core/contracts/generated/robot_contract.dart';
import 'package:robot_ucab_app/core/demo/simulacion_pista.dart';
import 'package:robot_ucab_app/core/models/estado.dart';
import 'package:robot_ucab_app/core/mqtt/mqtt_service.dart';
import 'package:robot_ucab_app/core/operacion/capa3_operacional.dart';
import 'package:robot_ucab_app/features/auth/catalogo_pistas.dart';
import 'package:robot_ucab_app/features/datos/historial_datos.dart';
import 'package:robot_ucab_app/features/telemetria/pantalla_controles.dart';

void main() {
  group('MqttService · timeout de ACK (RobotMqttContract.ackTimeoutMs)', () {
    testWidgets(
      'tras 5 s sin ACK libera esperandoAck y expone resultado desconocido',
      (WidgetTester tester) async {
        final MqttService servicio = MqttService();
        addTearDown(servicio.dispose);

        servicio.debugRegistrarOrdenPendiente('adelante');
        expect(servicio.esperandoAck, isTrue);
        expect(servicio.ackExpirado, isFalse);
        expect(servicio.estadoAck, 'esperando ACK');

        // Antes del límite (4999 ms), sigue esperando confirmación.
        await tester.pump(
          const Duration(milliseconds: RobotMqttContract.ackTimeoutMs - 1),
        );
        expect(servicio.esperandoAck, isTrue);
        expect(servicio.ackExpirado, isFalse);

        // Al cumplirse exactamente 5000 ms, se libera la espera.
        await tester.pump(const Duration(milliseconds: 1));
        expect(servicio.esperandoAck, isFalse);
        expect(servicio.ackExpirado, isTrue);
        expect(servicio.estadoAck, 'resultado desconocido');
        expect(servicio.ultimoError, contains('resultado desconocido'));
      },
    );

    testWidgets(
      'si el ACK llega antes de 5 s cancela el timer y marca la orden confirmada',
      (WidgetTester tester) async {
        final MqttService servicio = MqttService();
        addTearDown(servicio.dispose);

        final String id = servicio.debugRegistrarOrdenPendiente('frenar');
        expect(servicio.esperandoAck, isTrue);

        await tester.pump(const Duration(milliseconds: 1200));
        servicio.debugProcesarAck('{"id":"$id","recibidas":1,"t":1200}');

        expect(servicio.esperandoAck, isFalse);
        expect(servicio.ackExpirado, isFalse);
        expect(servicio.estadoAck, 'confirmada');

        // Avanzar más allá del timeout no debe marcarla expirada.
        await tester.pump(
          const Duration(milliseconds: RobotMqttContract.ackTimeoutMs),
        );
        expect(servicio.ackExpirado, isFalse);
        expect(servicio.estadoAck, 'confirmada');
      },
    );

    testWidgets(
      'dispose() cancela el timer de ACK sin dejar temporizadores pendientes',
      (WidgetTester tester) async {
        final MqttService servicio = MqttService();
        servicio.debugRegistrarOrdenPendiente('izquierda');
        expect(servicio.esperandoAck, isTrue);

        servicio.dispose();

        // Si el timer no se hubiera cancelado, FakeAsync fallaría al cerrar el test.
        await tester.pump(
          const Duration(milliseconds: RobotMqttContract.ackTimeoutMs),
        );
      },
    );

    testWidgets(
      'PantallaControles muestra aviso claro de resultado desconocido cuando expira el ACK',
      (WidgetTester tester) async {
        final MqttService servicio = MqttService();
        addTearDown(servicio.dispose);

        await tester.pumpWidget(
          ChangeNotifierProvider<MqttService>.value(
            value: servicio,
            child: const MaterialApp(home: Scaffold(body: PantallaControles())),
          ),
        );

        servicio.debugRegistrarOrdenPendiente('adelante');
        await tester.pump();
        expect(find.text('ESPERANDO'), findsOneWidget);

        await tester.pump(
          const Duration(milliseconds: RobotMqttContract.ackTimeoutMs),
        );
        expect(find.text('SIN ACK'), findsOneWidget);
        expect(find.textContaining('resultado desconocido'), findsWidgets);
      },
    );
  });

  group('MqttService · ACK de órdenes consecutivas y desconexión', () {
    testWidgets(
      'cada orden conserva su propio timeout: la segunda no cancela la primera',
      (WidgetTester tester) async {
        final MqttService servicio = MqttService();
        addTearDown(servicio.dispose);

        final String id1 = servicio.debugRegistrarOrdenPendiente('adelante');
        await tester.pump(const Duration(milliseconds: 2000));
        final String id2 = servicio.debugRegistrarOrdenPendiente('izquierda');
        expect(servicio.acksPendientes, 2);

        // ACK solo de la primera: la segunda sigue esperando.
        servicio.debugProcesarAck('{"id":"$id1","recibidas":1,"t":2000}');
        expect(servicio.acksPendientes, 1);
        expect(servicio.esperandoAck, isTrue);

        // La segunda expira a sus propios 5 s (no a los de la primera).
        await tester.pump(
          const Duration(milliseconds: RobotMqttContract.ackTimeoutMs - 1),
        );
        expect(servicio.esperandoAck, isTrue);
        await tester.pump(const Duration(milliseconds: 1));
        expect(servicio.esperandoAck, isFalse);
        expect(servicio.ackExpirado, isTrue);
        expect(servicio.acksPendientes, 0);
        expect(id2, isNot(id1));
      },
    );

    testWidgets(
      'la primera orden sin ACK expira aunque se haya enviado otra después',
      (WidgetTester tester) async {
        final MqttService servicio = MqttService();
        addTearDown(servicio.dispose);

        servicio.debugRegistrarOrdenPendiente('adelante');
        await tester.pump(const Duration(milliseconds: 3000));
        final String id2 = servicio.debugRegistrarOrdenPendiente('frenar');
        servicio.debugProcesarAck('{"id":"$id2","recibidas":1,"t":3000}');
        expect(servicio.acksPendientes, 1, reason: 'la primera sigue viva');

        await tester.pump(const Duration(milliseconds: 2000));
        expect(servicio.acksPendientes, 0);
        expect(servicio.ultimoError, contains('"adelante"'));
        expect(servicio.ultimoError, contains('resultado desconocido'));
        // La última orden (frenar) quedó confirmada.
        expect(servicio.estadoAck, 'confirmada');
      },
    );

    testWidgets(
      'desconectar con ACK pendiente lo resuelve como resultado desconocido y no cuelga la UI',
      (WidgetTester tester) async {
        final MqttService servicio = MqttService();
        addTearDown(servicio.dispose);

        servicio.debugRegistrarOrdenPendiente('adelante');
        servicio.debugRegistrarOrdenPendiente('derecha');
        expect(servicio.esperandoAck, isTrue);
        int avisos = 0;
        servicio.addListener(() => avisos++);

        servicio.desconectar();

        expect(servicio.esperandoAck, isFalse);
        expect(servicio.ackExpirado, isTrue);
        expect(servicio.estadoAck, 'resultado desconocido');
        expect(servicio.acksPendientes, 0);
        expect(servicio.ultimoError, contains('resultado desconocido'));
        expect(avisos, greaterThan(0), reason: 'la UI se entera');

        // Sin timers huérfanos: pasado el timeout no cambia nada más.
        await tester.pump(
          const Duration(milliseconds: RobotMqttContract.ackTimeoutMs),
        );
        expect(servicio.esperandoAck, isFalse);
        expect(servicio.estadoAck, 'resultado desconocido');
      },
    );

    testWidgets(
      'PantallaControles deja de mostrar ESPERANDO al desconectar con ACK pendiente',
      (WidgetTester tester) async {
        final MqttService servicio = MqttService();
        addTearDown(servicio.dispose);
        await tester.pumpWidget(
          ChangeNotifierProvider<MqttService>.value(
            value: servicio,
            child: const MaterialApp(home: Scaffold(body: PantallaControles())),
          ),
        );
        servicio.debugRegistrarOrdenPendiente('adelante');
        await tester.pump();
        expect(find.text('ESPERANDO'), findsOneWidget);

        servicio.desconectar();
        await tester.pump();
        expect(find.text('ESPERANDO'), findsNothing);
        expect(find.text('SIN ACK'), findsOneWidget);
      },
    );
  });

  group('Demo aislada de la sesión conectada', () {
    test('iniciarSimulacion reinicia Capa 3 y órdenes antes de sembrar la Demo', () {
      final MqttService servicio = MqttService();
      addTearDown(servicio.dispose);

      // Estado de una sesión conectada anterior: alerta MPU y orden pendiente.
      servicio.debugMarcarConectado();
      servicio.debugProcesarAlertaMpu(
        '{"alerta":"impacto","valor":3.1,"timestamp":1000}',
      );
      expect(servicio.capa3.estadoRuta, EstadoRutaOperacional.errorSeguridad);
      servicio.debugRegistrarOrdenPendiente('adelante');
      final Capa3OperacionalController anterior = servicio.capa3;

      servicio.iniciarSimulacion(longitudM: largoPistaCM);

      expect(servicio.capa3, isNot(same(anterior)));
      expect(servicio.capa3.alertaMpu, isNull);
      expect(
        servicio.capa3.estadoRuta,
        isNot(EstadoRutaOperacional.errorSeguridad),
      );
      expect(servicio.capa3.tipoRuta, TipoRutaOperacional.lineal);
      expect(servicio.capa3.paradaConfigurada, isTrue);
      expect(servicio.capa3.estadoPedido, EstadoPedidoOperacional.sinPedido);
      expect(servicio.esperandoAck, isFalse);
      expect(servicio.estadoAck, isNull);
      expect(servicio.acksPendientes, 0);
      expect(servicio.ultimoComando, isNull);
      expect(servicio.puedeEnviarOrdenes, isTrue);
      servicio.detenerSimulacion();
    });
  });

  group('Pista C lineal (Demo)', () {
    test(
      '3 segmentos: estaciones 2 / 4 / 6 m, iguales a los PC del catálogo',
      () {
        final SimulacionPista s = SimulacionPista(
          longitudM: largoPistaCM,
          lineal: true,
          puntosControlM: pistaDemoC().metricas!.puntosControlM,
        );
        expect(pistaDemoC().metricas!.puntosControlM, <double>[2.0, 4.0, 6.0]);
        expect(pistaDemoC().metricas!.segmentosValidados.length, 3);
        expect(pistaDemoC().metricas!.completa, isTrue);
        final List<PerfilSeccion> seg = pistaDemoC().metricas!.perfilesSeccion;
        expect(
          <double>[for (final PerfilSeccion x in seg) x.desdeM],
          <double>[0, 2, 4],
        );
        expect(
          <double>[for (final PerfilSeccion x in seg) x.hastaM],
          <double>[2, 4, 6],
        );
        expect(s.puntosControlM, <double>[2.0, 4.0, 6.0]);
        expect(s.posiciones[DestinoPista.cuartoComponentes], 0.0);
        expect(s.posiciones[DestinoPista.puntoControl], 2.0);
        expect(s.posiciones[DestinoPista.laboratorio1], 6.0);
        // Por defecto (sin PC explícitos) el largo de la Demo usa los mismos.
        final SimulacionPista d = SimulacionPista(
          longitudM: largoPistaCM,
          lineal: true,
        );
        expect(d.posiciones[DestinoPista.laboratorio1], 6.0);
        expect(d.puntosControlM, <double>[2.0, 4.0, 6.0]);
      },
    );

    test('entrega en cada estación (2, 4 y 6 m) sin pasarse ni volver a 0', () {
      for (final double destino in <double>[2.0, 4.0, 6.0]) {
        final SimulacionPista s = SimulacionPista(
          longitudM: largoPistaCM,
          lineal: true,
        );
        s.iniciarEntrega(destino);
        expect(s.posicionM, 0.0);
        double previa = 0;
        for (int i = 0; i < 40 * 20 && !s.llegoA(destino); i++) {
          s.avanzar(0.05);
          expect(s.posicionM, greaterThanOrEqualTo(previa - 1e-9));
          expect(s.posicionM, lessThanOrEqualTo(destino + 0.05));
          previa = s.posicionM;
        }
        expect(s.llegoA(destino), isTrue, reason: '$destino m');
        expect(s.posicionM, closeTo(destino, 0.05));
        // Se queda en la estación
        s.avanzar(20);
        expect(s.posicionM, closeTo(destino, 0.05), reason: '$destino m');
      }
    });

    test('el recorrido 0 → 6 m llega a la META sin wrap-around a 0 m', () {
      final SimulacionPista s = SimulacionPista(
        longitudM: largoPistaCM,
        lineal: true,
      );
      s.iniciarVueltaCompleta();
      double previa = s.posicionM;
      double maxima = previa;
      for (int i = 0; i < 40 * 20; i++) {
        s.avanzar(0.05);
        final double p = s.posicionM;
        expect(
          p,
          greaterThanOrEqualTo(previa - 1e-9),
          reason: 't=${s.tiempoS}',
        );
        expect(p, lessThanOrEqualTo(largoPistaCM + 1e-9));
        previa = p;
        if (p > maxima) maxima = p;
      }
      expect(s.vueltaCompletada, isTrue);
      expect(maxima, closeTo(largoPistaCM, 0.05));
      expect(s.posicionM, closeTo(largoPistaCM, 0.05));
      expect(s.fraccion, closeTo(1.0, 0.01));
      expect(s.ultimoEvento!.texto, contains('META'));
      // Sigue en la META aunque pase más tiempo.
      s.avanzar(30);
      expect(s.posicionM, closeTo(largoPistaCM, 0.05));
    });

    test(
      'con orden auto recorre PC1 (2 m) y se queda en la META (6 m)',
      () {
        final SimulacionPista s = SimulacionPista(
          longitudM: largoPistaCM,
          lineal: true,
        );
        // Nace detenida en la base: solo se mueve con una orden explícita.
        expect(s.enBase, isTrue);
        s.avanzar(5);
        expect(s.posicionM, 0.0);
        expect(s.aplicarOrden('auto'), isTrue);
        expect(s.destino, DestinoPista.puntoControl);
        expect(s.distanciaAlDestino, closeTo(2.0, 1e-9));
        double previa = 0;
        for (int i = 0; i < 120 * 20; i++) {
          s.avanzar(0.05);
          expect(s.posicionM, greaterThanOrEqualTo(previa - 1e-9));
          previa = s.posicionM;
        }
        expect(s.destino, DestinoPista.laboratorio1);
        expect(s.fase, FaseMision.enDestino);
        expect(s.posicionM, closeTo(6.0, 0.05));
      },
    );

    test('MqttService arranca la Demo de 6 m con el modelo lineal', () {
      final MqttService servicio = MqttService();
      addTearDown(servicio.dispose);
      servicio.iniciarSimulacion(longitudM: largoPistaCM);
      expect(servicio.pista!.lineal, isTrue);
      expect(servicio.pista!.posiciones[DestinoPista.laboratorio1], 6.0);
      servicio.detenerSimulacion();
      // El circuito canónico sigue siendo cerrado.
      servicio.iniciarSimulacion();
      expect(servicio.pista!.lineal, isFalse);
      servicio.detenerSimulacion();
    });
  });

  group('HistorialDatos sin duplicados de paquete Demo', () {
    testWidgets(
      'registra una fila por paquete (cada 2 s), no por refresco de 250 ms',
      (WidgetTester tester) async {
        final MqttService servicio = MqttService();
        final HistorialDatos historial = HistorialDatos(servicio);
        addTearDown(() {
          historial.dispose();
          servicio.dispose();
        });
        servicio.iniciarSimulacion(longitudM: largoPistaCM);
        // 6 s de Demo = 24 refrescos de 250 ms y 3 paquetes nuevos.
        for (int i = 0; i < 24; i++) {
          await tester.pump(const Duration(milliseconds: 250));
        }
        final List<int> numeros = <int>[
          for (final LecturaHistorial l in historial.lecturas) l.numero,
        ];
        expect(numeros.toSet().length, numeros.length, reason: '$numeros');
        expect(historial.total, inInclusiveRange(3, 4));
        servicio.detenerSimulacion();
      },
    );

    test('ignora el estado base en cero y reinicia la numeración', () {
      final MqttService servicio = MqttService();
      final HistorialDatos historial = HistorialDatos(servicio);
      servicio.iniciarSimulacion();
      final int tras1 = historial.total;
      expect(tras1, greaterThan(0));
      servicio.detenerSimulacion(); // estado base #0: no se registra
      expect(historial.total, tras1);
      expect(
        historial.lecturas.every((LecturaHistorial l) => l.numero != 0),
        isTrue,
      );
      const Estado e = Estado(
        numero: 5,
        modo: 'auto',
        bateria: 80,
        bateriaV: 11.5,
        ordenes: 0,
        lineaMm: 0,
        vIzq: 0,
        vDer: 0,
        t: 1,
      );
      historial.registrar(e, null);
      expect(historial.total, tras1 + 1);
      historial.dispose();
      servicio.dispose();
    });
  });
}
