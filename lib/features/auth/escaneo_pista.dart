import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'catalogo_pistas.dart';

/// Etapas del escaneo de una pista nueva, alineadas con el **protocolo de 5
/// escaneos del Gemelo Digital (`P05`)**:
///
/// 1. **Escaneo 1/5 · Muestreo base:** recorrido lento (0,228 m/s) que mide la
///    geometría y la longitud total y guarda un punto cada 2 s.
/// 2. **Escaneo 2/5 · Ruta con 3 segmentos:** recorrido a crucero (0,41 m/s,
///    un punto cada 1 s) que divide la ruta en `S1`, `S2` y `S3` con `PC1`–`PC3`
///    en tercios iguales (o en un **tramo único** si la ruta mide < 2,0 m).
/// 3. **Calibración 3/5, 4/5 y 5/5:** tres viajes completos a crucero; cada uno
///    verifica la ruta contra los anteriores y **consolida un segmento**:
///    3/5 → `S1` (cian), 4/5 → `S2` (ámbar), 5/5 → `S3` (violeta). Al terminar,
///    la pista queda **Calibrada · Lista (5/5)**.
enum EtapaEscaneo {
  lecturaLenta(
    'Escaneo 1/5 · Muestreo base',
    'Geometría y longitud total: un punto cada 2 s a 0,228 m/s',
  ),
  pasadaNormal(
    'Escaneo 2/5 · Ruta con 3 segmentos',
    'S1, S2 y S3 con PC1–PC3 en tercios: un punto cada 1 s a 0,41 m/s',
  ),
  viaje1(
    'Escaneo 3/5 · Calibración S1',
    'Viaje completo que verifica la ruta y consolida S1 · Base → PC1',
  ),
  viaje2(
    'Escaneo 4/5 · Calibración S2',
    'Viaje completo que verifica la ruta y consolida S2 · PC1 → PC2',
  ),
  viaje3(
    'Escaneo 5/5 · Calibración S3',
    'Viaje completo que verifica la ruta y consolida S3 · PC2 → PC3',
  ),
  completado('Calibrada · Lista (5/5)', 'Pista lista para operar');

  const EtapaEscaneo(this.titulo, this.detalle);

  final String titulo;
  final String detalle;

  /// Número de escaneo (`1..5`); el estado final cuenta como el 5.
  int get numero => this == completado ? 5 : index + 1;

  /// `true` en los escaneos de calibración (3/5, 4/5 y 5/5).
  bool get esViaje =>
      this == EtapaEscaneo.viaje1 ||
      this == EtapaEscaneo.viaje2 ||
      this == EtapaEscaneo.viaje3;

  /// Segmento (0, 1 o 2) que consolida la calibración actual.
  int? get segmento => switch (this) {
    EtapaEscaneo.viaje1 => 0,
    EtapaEscaneo.viaje2 => 1,
    EtapaEscaneo.viaje3 => 2,
    _ => null,
  };
}

/// Una muestra registrada durante el escaneo (como las filas de «Datos
/// exactos» de `P05`).
@immutable
class MuestraEscaneo {
  const MuestraEscaneo({
    required this.escaneo,
    required this.n,
    required this.tS,
    required this.sM,
    required this.paredCm,
    required this.velocidadMs,
    this.segmento,
  });

  /// Escaneo al que pertenece (`1..5`).
  final int escaneo;

  /// Número correlativo dentro de su escaneo (`1, 2, ...`).
  final int n;

  /// Tiempo dentro de su escaneo (s).
  final double tS;

  /// Distancia recorrida sobre la ruta (m).
  final double sM;

  /// Pared fija de referencia leída por el HC-SR04P frontal (cm).
  final double paredCm;
  final double velocidadMs;

  /// Segmento (0 = `S1` ...) o `null` en el Escaneo 1 (aún sin segmentar).
  final int? segmento;
}

/// Análisis de un segmento (`S1`, `S2`, `S3`) en el panel de datos.
@immutable
class AnalisisSegmento {
  const AnalisisSegmento({
    required this.indice,
    required this.desdeM,
    required this.hastaM,
    required this.verificado,
    required this.pasadas,
    required this.paredMediaCm,
    this.desviacionCm,
    this.consistenciaPct,
  });

  final int indice;
  final double desdeM;
  final double hastaM;

  /// `true` cuando su escaneo de calibración ya lo consolidó.
  final bool verificado;

  /// Pasadas con lecturas del segmento (Escaneo 2 + calibraciones).
  final int pasadas;
  final double paredMediaCm;

  /// Diferencia máx.–mín. (cm) de la pared media entre pasadas (≥ 2 pasadas).
  final double? desviacionCm;

  /// Consistencia entre pasadas (%), derivada de [desviacionCm].
  final double? consistenciaPct;

  String get id => 'S${indice + 1}';
}

/// Puntos de control de una pista de [largoM] metros según `P05`: tercios
/// iguales (`L/3`, `2·L/3`, `L`) o, si la ruta mide menos de
/// [EscaneoPista.umbralTramoUnicoM], un **tramo único directo** (`[L]`).
List<double> puntosControlEscaneo(double largoM) {
  if (largoM < EscaneoPista.umbralTramoUnicoM) {
    return <double>[double.parse(largoM.toStringAsFixed(2))];
  }
  return puntosControlEquitativos(largoM);
}

/// Escaneo de una pista nueva (**simulación SIL**, determinista: sin `Random`
/// ni reloj). Se avanza con [avanzar] en segundos de simulación y conserva su
/// progreso entre aperturas de la pantalla (pausa / **Continuar escaneo**).
/// No usa MQTT.
class EscaneoPista extends ChangeNotifier {
  EscaneoPista({
    required this.pistaId,
    required this.largoEstimadoM,
    this.geometria = TipoGeometriaPista.circuitoCerrado,
  }) {
    _iniciarEtapa();
  }

  final String pistaId;

  /// Largo estimado al crear la pista: es el recorrido real de la simulación.
  final double largoEstimadoM;

  /// Geometría de la pista elegida al crearla (`circuitoCerrado` o `lineal`).
  final TipoGeometriaPista geometria;

  /// Velocidad del Escaneo 1 (`P05`): PWM lento 0,40 × 0,57 m/s = 0,228 m/s.
  static const double velocidadLentaMs = 0.228;

  /// Crucero real (`TG_ROBOT.velocidad.cruceroMs`), Escaneos 2–5.
  static const double velocidadNormalMs = 0.41;

  /// Un punto cada 2 s en el Escaneo 1 y en la calibración; cada 1 s en el 2.
  static const double muestraBaseS = 2.0;
  static const double muestraSegmentosS = 1.0;

  /// Una ruta más corta no se subdivide: tramo único directo (`P05`).
  static const double umbralTramoUnicoM = 2.0;

  static const int totalEscaneos = 5;

  /// Pasadas de calibración que recibe cada segmento (3/5, 4/5 y 5/5).
  static const int lecturasRequeridasPorSegmento = 3;

  /// Cuentas del encoder por vuelta de rueda (11 PPR × 1:21,3 × 4 flancos).
  static const double cuentasPorVuelta = 11 * 21.3 * 4;
  static const double diametroRuedaM = 0.065;

  EtapaEscaneo _etapa = EtapaEscaneo.lecturaLenta;
  double _t = 0; // segundos dentro de la etapa
  double _tTotal = 0;
  double _proximaMuestraS = 0;
  int _nEnEscaneo = 0;
  bool _pausado = false;

  double? _largoMedidoM;
  int? _cuentasOdometria;
  double? _frenteMinimoCm;
  double? _frenteMedioCm;
  List<double> _puntosControl = const <double>[];
  List<double> _firma = const <double>[];
  List<bool> _segmentos = <bool>[false, false, false];
  List<int> _lecturasSegmento = <int>[0, 0, 0];
  final List<double> _tiemposEscaneo = <double>[];
  final List<MuestraEscaneo> _muestras = <MuestraEscaneo>[];

  EtapaEscaneo get etapa => _etapa;
  bool get completado => _etapa == EtapaEscaneo.completado;
  double get tiempoTotalS => _tTotal;
  double? get largoMedidoM => _largoMedidoM;
  int? get cuentasOdometria => _cuentasOdometria;
  double? get frenteMinimoCm => _frenteMinimoCm;
  double? get frenteMedioCm => _frenteMedioCm;
  List<double> get puntosControlM => List<double>.unmodifiable(_puntosControl);
  List<double> get firmaParedesCm => List<double>.unmodifiable(_firma);
  List<bool> get segmentosValidados => List<bool>.unmodifiable(_segmentos);
  List<int> get lecturasSegmento => List<int>.unmodifiable(_lecturasSegmento);

  /// Duración (s) de cada escaneo terminado, en orden (`1/5`, `2/5`, ...).
  List<double> get tiemposEscaneoS =>
      List<double>.unmodifiable(_tiemposEscaneo);

  /// Duración (s) de los escaneos de calibración terminados (3/5, 4/5, 5/5).
  List<double> get tiemposViajeS => <double>[
    for (int k = 2; k < 5; k++)
      k < _tiemposEscaneo.length ? _tiemposEscaneo[k] : 0,
  ];

  /// Todas las muestras registradas (Escaneos 1–5).
  List<MuestraEscaneo> get muestras =>
      List<MuestraEscaneo>.unmodifiable(_muestras);

  /// `true` mientras el escaneo está en pausa (no avanza con [avanzar]).
  bool get pausado => _pausado;

  /// Pausa o reanuda el escaneo sin perder el progreso.
  void pausar(bool valor) {
    if (_pausado == valor || completado) return;
    _pausado = valor;
    notifyListeners();
  }

  /// Número de segmentos de la ruta: 3, o 1 en un tramo único (< 2,0 m).
  int get cantidadSegmentos => _puntosControl.isEmpty
      ? (largoM < umbralTramoUnicoM ? 1 : 3)
      : _puntosControl.length;

  /// `true` si la ruta es un tramo único directo (< 2,0 m).
  bool get tramoUnico => cantidadSegmentos == 1;

  List<PerfilSeccion> get perfilesSeccion => <PerfilSeccion>[
    for (final AnalisisSegmento a in analisisSegmentos)
      if (a.verificado)
        PerfilSeccion(
          indice: a.indice,
          nombre: _nombreSegmento(a.indice),
          desdeM: a.desdeM,
          hastaM: a.hastaM,
          tiempoEstimadoS: double.parse(
            ((a.hastaM - a.desdeM) / velocidadNormalMs).toStringAsFixed(2),
          ),
          velocidadRefMs: velocidadNormalMs,
          paredFijaCm: a.paredMediaCm,
          muestrasViajes: _lecturasSegmento[a.indice],
        ),
  ];

  String _nombreSegmento(int i) {
    if (tramoUnico) return 'S1 · Tramo único (Base → PC1)';
    return switch (i) {
      0 => 'S1 · Base → PC1',
      1 => 'S2 · PC1 → PC2',
      _ => 'S3 · PC2 → PC3',
    };
  }

  /// Nunca se muestra una silueta pre-dibujada antes de recorrer la pista.
  bool get siluetaPreviaVisible => false;

  /// Fracción de la ruta segmentada ya trazada (`0` en el Escaneo 1, `0..1`
  /// en el 2 y `1` en la calibración).
  double get fraccionRutaDescubierta {
    if (_etapa == EtapaEscaneo.lecturaLenta) return 0.0;
    if (_etapa == EtapaEscaneo.pasadaNormal) return progresoEtapa;
    return 1.0;
  }

  /// `true` cuando el largo medido en el Escaneo 1 coincide con el estimado.
  bool get distanciaVerificada =>
      _largoMedidoM != null && (_largoMedidoM! - largoEstimadoM).abs() <= 0.15;

  /// Total de lecturas de calibración por segmento completadas (`0..9`).
  int get totalLecturasCompletadas =>
      _lecturasSegmento.fold<int>(0, (int a, int b) => a + b);

  /// Largo de trabajo: el medido si ya existe, si no el estimado.
  double get largoM => _largoMedidoM ?? largoEstimadoM;

  /// Rango (m) del segmento [i] de la ruta segmentada.
  (double, double) rangoSegmento(int i) {
    final List<double> pc = _puntosControl.isEmpty
        ? puntosControlEscaneo(largoM)
        : _puntosControl;
    final int k = i.clamp(0, pc.length - 1);
    return (k == 0 ? 0.0 : pc[k - 1], k == pc.length - 1 ? largoM : pc[k]);
  }

  /// Segmento que consolida la calibración actual (en un tramo único, las 3
  /// calibraciones verifican el mismo `S1`).
  int? get segmentoEnCalibracion {
    final int? s = _etapa.segmento;
    if (s == null) return null;
    return math.min(s, cantidadSegmentos - 1);
  }

  /// Rango (m) del segmento en consolidación (calibración) o de toda la ruta.
  (double, double) get tramoActual {
    final int? s = segmentoEnCalibracion;
    return s == null ? (0, largoM) : rangoSegmento(s);
  }

  double get _velocidad => _etapa == EtapaEscaneo.lecturaLenta
      ? velocidadLentaMs
      : velocidadNormalMs;

  double get _largoEtapa =>
      _etapa == EtapaEscaneo.lecturaLenta ? largoEstimadoM : largoM;

  double get _intervaloMuestra =>
      _etapa == EtapaEscaneo.pasadaNormal ? muestraSegmentosS : muestraBaseS;

  /// Duración (s de simulación) del escaneo actual: un recorrido completo.
  double get duracionEtapaS => completado ? 0 : _largoEtapa / _velocidad;

  /// Avance del escaneo actual (0..1).
  double get progresoEtapa =>
      completado ? 1 : (_t / duracionEtapaS).clamp(0.0, 1.0);

  /// Posición del robot sobre la pista (m desde la base).
  double get posicionM => completado ? largoM : _largoEtapa * progresoEtapa;

  /// Velocidad actual del robot (m/s).
  double get velocidadMs => completado || _pausado ? 0 : _velocidad;

  /// Avance global (0..1), con los 5 escaneos de igual peso.
  double get progresoTotal {
    if (completado) return 1;
    return (_etapa.index + progresoEtapa) / totalEscaneos;
  }

  /// Escaneos terminados (`0..5`).
  int get escaneosCompletados => completado ? 5 : _etapa.index;

  /// Estado de calibración para el indicador: `1/5` … `5/5 · Lista`.
  String get estadoCalibracion =>
      completado ? '5/5 · Lista' : '${_etapa.numero}/5';

  // ------------------------------------------------- análisis de datos

  /// Puntos muestreados en todos los escaneos.
  int get puntosMuestreados => _muestras.length;

  /// Puntos muestreados en el escaneo [k] (`1..5`).
  int puntosEnEscaneo(int k) =>
      _muestras.where((MuestraEscaneo m) => m.escaneo == k).length;

  /// Distancia total recorrida en los escaneos (m).
  double get distanciaRecorridaM {
    double d = 0;
    for (int k = 0; k < escaneosCompletados; k++) {
      d += k == 0 ? largoEstimadoM : largoM;
    }
    if (!completado) d += posicionM;
    return d;
  }

  /// Velocidad media de todo el escaneo (m/s).
  double get velocidadMediaMs =>
      _tTotal <= 0 ? 0 : distanciaRecorridaM / _tTotal;

  /// Desglose por segmento (vacío hasta definir los segmentos en el 2/5).
  List<AnalisisSegmento> get analisisSegmentos {
    if (_puntosControl.isEmpty) return const <AnalisisSegmento>[];
    return <AnalisisSegmento>[
      for (int i = 0; i < _puntosControl.length; i++) _analizar(i),
    ];
  }

  AnalisisSegmento _analizar(int i) {
    final (double desde, double hasta) = rangoSegmento(i);
    final List<double> medias = <double>[];
    for (int k = 2; k <= totalEscaneos; k++) {
      final List<double> v = <double>[
        for (final MuestraEscaneo m in _muestras)
          if (m.escaneo == k && m.segmento == i) m.paredCm,
      ];
      if (v.isNotEmpty) {
        medias.add(v.reduce((double a, double b) => a + b) / v.length);
      }
    }
    double r1(double x) => double.parse(x.toStringAsFixed(1));
    final double media = medias.isEmpty
        ? (i < _firma.length ? _firma[i] : 135)
        : medias.reduce((double a, double b) => a + b) / medias.length;
    final double? desv = medias.length < 2
        ? null
        : r1(medias.reduce(math.max) - medias.reduce(math.min));
    return AnalisisSegmento(
      indice: i,
      desdeM: desde,
      hastaM: hasta,
      verificado: i < _segmentos.length && _segmentos[i],
      pasadas: medias.length,
      paredMediaCm: r1(media),
      desviacionCm: desv,
      consistenciaPct: desv == null
          ? null
          : r1((100 - desv * 5).clamp(0.0, 100.0)),
    );
  }

  // ------------------------------------------------------- simulación

  /// Avanza [dt] segundos de simulación (puede cruzar varios escaneos). En
  /// pausa no avanza.
  void avanzar(double dt) {
    if (completado || dt <= 0 || _pausado) return;
    double resto = dt;
    while (resto > 0 && !completado) {
      final double falta = duracionEtapaS - _t;
      if (resto < falta) {
        _t += resto;
        _tTotal += resto;
        resto = 0;
        _muestrear();
      } else {
        _t = duracionEtapaS;
        _tTotal += falta;
        resto -= falta;
        _muestrear();
        _cerrarEtapa();
      }
    }
    notifyListeners();
  }

  /// Completa todo el escaneo de una vez (pruebas).
  void completarTodo() {
    _pausado = false;
    while (!completado) {
      avanzar(duracionEtapaS - _t + 1e-9);
    }
  }

  void _iniciarEtapa() {
    _t = 0;
    _nEnEscaneo = 0;
    _registrarMuestra(0);
    _proximaMuestraS = _intervaloMuestra;
  }

  void _muestrear() {
    while (_t + 1e-9 >= _proximaMuestraS && _proximaMuestraS < duracionEtapaS) {
      _registrarMuestra(_proximaMuestraS);
      _proximaMuestraS += _intervaloMuestra;
    }
  }

  int _segmentoDe(double s) {
    final List<double> pc = _puntosControl.isEmpty
        ? puntosControlEscaneo(largoM)
        : _puntosControl;
    for (int i = 0; i < pc.length - 1; i++) {
      if (s < pc[i]) return i;
    }
    return pc.length - 1;
  }

  void _registrarMuestra(double t) {
    final int k = _etapa.numero;
    final double s = math.min(_largoEtapa, t * _velocidad);
    final int seg = _segmentoDe(s);
    final double base = 135 + 12 * math.sin(seg * 1.7 + largoEstimadoM);
    // Variación determinista pequeña por posición y por pasada (verificación).
    final double sesgo = k >= 3 ? (k - 3) * 0.6 + 0.4 * math.cos(seg + k) : 0;
    _nEnEscaneo++;
    _muestras.add(
      MuestraEscaneo(
        escaneo: k,
        n: _nEnEscaneo,
        tS: double.parse(t.toStringAsFixed(2)),
        sM: double.parse(s.toStringAsFixed(3)),
        paredCm: double.parse(
          (base + 1.5 * math.sin(2.3 * s + seg) + sesgo).toStringAsFixed(1),
        ),
        velocidadMs: _velocidad,
        segmento: k == 1 ? null : seg,
      ),
    );
  }

  void _cerrarEtapa() {
    // Punto final del recorrido (si no coincide con el último muestreado).
    final MuestraEscaneo ult = _muestras.last;
    if (ult.escaneo != _etapa.numero ||
        (ult.tS - duracionEtapaS).abs() > 1e-6) {
      _registrarMuestra(duracionEtapaS);
    }
    _tiemposEscaneo.add(double.parse(duracionEtapaS.toStringAsFixed(1)));
    switch (_etapa) {
      case EtapaEscaneo.lecturaLenta:
        // Odometría: cuentas enteras del encoder → metros (cuantización real)
        final double vuelta = math.pi * diametroRuedaM;
        _cuentasOdometria = (largoEstimadoM / vuelta * cuentasPorVuelta)
            .round();
        _largoMedidoM = double.parse(
          (_cuentasOdometria! / cuentasPorVuelta * vuelta).toStringAsFixed(3),
        );
        _frenteMinimoCm = 62;
        _frenteMedioCm = 148;
      case EtapaEscaneo.pasadaNormal:
        // 3 PC en tercios (P05) o tramo único directo si la ruta < 2,0 m.
        _puntosControl = puntosControlEscaneo(largoM);
        final int n = _puntosControl.length;
        _segmentos = List<bool>.filled(n, false);
        _lecturasSegmento = List<int>.filled(n, 0);
        _firma = <double>[
          for (final AnalisisSegmento a in analisisSegmentos) a.paredMediaCm,
        ];
      case EtapaEscaneo.viaje1:
      case EtapaEscaneo.viaje2:
      case EtapaEscaneo.viaje3:
        // Viaje completo: cada segmento suma una pasada de calibración y se
        // consolida el segmento de este escaneo (3/5 S1, 4/5 S2, 5/5 S3).
        for (int i = 0; i < _lecturasSegmento.length; i++) {
          _lecturasSegmento[i]++;
        }
        _segmentos[segmentoEnCalibracion!] = true;
      case EtapaEscaneo.completado:
        return;
    }
    _etapa = EtapaEscaneo.values[_etapa.index + 1];
    if (completado) {
      _t = 0;
      _pausado = false;
      _firma = <double>[
        for (final AnalisisSegmento a in analisisSegmentos) a.paredMediaCm,
      ];
    } else {
      _iniciarEtapa();
    }
  }

  /// Métricas para el catálogo (solo cuando la pista quedó calibrada 5/5).
  MetricasPista? get metricas {
    if (!completado) return null;
    return MetricasPista(
      largoM: largoM,
      puntosControlM: List<double>.of(_puntosControl),
      segmentosValidados: List<bool>.of(_segmentos),
      lecturasPorSegmento: List<int>.of(_lecturasSegmento),
      perfilesSeccion: perfilesSeccion,
      frenteMinimoCm: _frenteMinimoCm,
      frenteMedioCm: _frenteMedioCm,
      firmaParedesCm: List<double>.of(_firma),
      giroTotalGrados: geometria == TipoGeometriaPista.lineal ? 0 : 360,
    );
  }
}
