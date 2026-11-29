import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:mqtt_client/mqtt_client.dart';
import 'package:uuid/uuid.dart';

import '../alertas/centro_alertas.dart';
import '../analitica/analitica_sesion.dart';
import '../config/brokers.dart';
import '../contracts/generated/robot_contract.dart';
import '../demo/pedidos_demo.dart';
import '../demo/simulacion_pista.dart';
import '../models/estado.dart';
import '../models/orden_ack.dart';
import '../models/ultrasonido.dart';
import '../operacion/capa3_operacional.dart';
import '../pistas/trazado_pista.dart';
import 'mqtt_client_platform_stub.dart'
    if (dart.library.io) 'mqtt_client_platform_io.dart'
    if (dart.library.js_interop) 'mqtt_client_platform_web.dart';

/// Estado del enlace con el broker, para que la UI muestre el semáforo.
enum EstadoConexion { desconectado, conectando, conectado, error }

/// Cliente MQTT de la app: conecta, se suscribe a la telemetría del robot y
/// decodifica el JSON en objetos [Estado].
///
/// Reglas de diseño (las mismas del firmware, para no bloquear la UI):
///  * Ningún `await` bloquea el hilo principal: todo pasa por `Future` y `Timer`.
///  * La reconexión la maneja un `Timer` con espera creciente 3 s → 6 s → 12 s →
///    24 s → 30 s (tope). Por eso `autoReconnect` del cliente queda **apagado**.
///  * **Respaldo de broker:** si un broker falla [_intentosPorBroker] veces
///    seguidas, se pasa al siguiente de la lista [brokers] (HiveMQ → EMQX →
///    Mosquitto → vuelta a empezar). Cada intento crea un cliente nuevo con un
///    `clientId` UUID distinto.
///  * El stream `updates` se crea dentro de `connect()`: se escucha **después**
///    de conectar y se reengancha en cada conexión, nunca en el constructor.
///
/// Limitación conocida: TCP plano 1883 en nativo; WebSocket `wss` en web.
class MqttService extends ChangeNotifier {
  MqttService({
    this.topicoEstado = RobotMqttContract.topicoEstado,
    this.topicoOrdenes = RobotMqttContract.topicoOrdenes,
    this.topicoAck = RobotMqttContract.topicoAck,
    this.topicoUltrasonido = RobotMqttContract.topicoUltrasonido,
    this.topicoAlertas = RobotMqttContract.topicoAlertas,
    this.topicoRutasEstado = RobotMqttContract.topicoRutasEstado,
    this.topicoRutasEscaneo = RobotMqttContract.topicoRutasEscaneo,
    this.topicoRutasReposicionamiento =
        RobotMqttContract.topicoRutasReposicionamiento,
    this.topicoPedidosSolicitud = RobotMqttContract.topicoPedidosSolicitud,
    this.topicoPedidosCancelacion = RobotMqttContract.topicoPedidosCancelacion,
    this.topicoPedidosEstado = RobotMqttContract.topicoPedidosEstado,
    this.topicoSensoresInercial = RobotMqttContract.topicoSensoresInercial,
  });

  /// Tópico de telemetría del robot (QoS 0, cada 2 s).
  final String topicoEstado;

  /// Tópico donde la app publica las órdenes al robot (QoS 1).
  final String topicoOrdenes;

  /// Tópico donde el robot confirma cada orden (QoS 1).
  final String topicoAck;

  /// Tópico de los 2 sensores ultrasónicos: `frente_cm` y `atras_cm` (QoS 0).
  final String topicoUltrasonido;

  /// Tópico de alertas del robot (QoS 2): `{"n","tipo","prueba","valor","t"}`
  /// y alertas críticas MPU-6050 (`impacto|inclinacion|atascamiento`).
  final String topicoAlertas;

  /// Tópicos de Capa 3 Operacional y seguridad inercial MPU-6050 (`v2.0.0`).
  final String topicoRutasEstado;
  final String topicoRutasEscaneo;
  final String topicoRutasReposicionamiento;
  final String topicoPedidosSolicitud;
  final String topicoPedidosCancelacion;
  final String topicoPedidosEstado;
  final String topicoSensoresInercial;

  /// Controlador ortogonal de Capa 3 (Rutas + Pedidos + MPU-6050).
  Capa3OperacionalController _capa3 = Capa3OperacionalController();

  /// Controlador de la **Capa 3 Operacional**. Se reemplaza por uno limpio al
  /// iniciar la Demo para que no sobreviva ruta, pedido ni alerta de una
  /// sesión conectada anterior.
  Capa3OperacionalController get capa3 => _capa3;

  /// Centro de Alertas (P11): alertas activas y registro reciente.
  final CentroAlertas centroAlertas = CentroAlertas();

  /// Analítica de la sesión (P12): se reinicia al detener el demo o a mano.
  final AnaliticaSesion analitica = AnaliticaSesion();

  /// Órdenes recientes enviadas por esta app, por id (para medir la latencia).
  static const int _maxOrdenesGuardadas = 50;

  static const Duration _esperaMinima = Duration(seconds: 1);
  static const Duration _esperaMaxima = Duration(seconds: 30);

  /// Si no llega telemetría en este tiempo, se considera el enlace caído.
  static const Duration _limiteSinDatos = Duration(seconds: 8);

  /// Intentos contra un mismo broker antes de saltar al de respaldo (1 para fallback ágil en web).
  static const int _intentosPorBroker = 1;

  MqttClient? _cliente;
  StreamSubscription<List<MqttReceivedMessage<MqttMessage>>>? _suscripcion;
  Timer? _temporizadorReintento;
  Duration _esperaActual = _esperaMinima;

  // Modo Demo (telemetría simulada, sin red)
  // La simulación física avanza cada 250 ms (mapa fluido); la analítica P12 y
  // el CSV reciben una muestra cada 2 s, como antes.
  static const Duration _periodoDemo = Duration(milliseconds: 250);
  static const int _ticksPorMuestra = 8;
  Timer? _temporizadorDemo;
  final Set<Timer> _timersAckDemo = <Timer>{};
  SimulacionPista? _pista;
  int _ticksDemo = 0;
  int _publicadosDemo = 0;
  int _ordenesDemo = 0;
  int _tDemo = 0;
  bool _simulando = false;

  // Pedido simulado de la Demo (Usuario ↔ Admin). Nunca se publica en MQTT.
  PedidoDemo? _pedidoDemo;
  int _contadorPedidosDemo = 0;

  int _indiceBroker = 0;
  int _intentosEnBroker = 0;

  bool _descartado = false;
  bool _desconexionManual = false;

  EstadoConexion _conexion = EstadoConexion.desconectado;
  Estado? _ultimoEstado;
  Ultrasonido? _ultimoUltrasonido;
  DateTime? _ultimoMensaje;
  String? _ultimoError;

  final Map<String, _OrdenEnviada> _ordenes = <String, _OrdenEnviada>{};
  /// Timeout de ACK **por orden** (id → timer): órdenes consecutivas no se
  /// cancelan entre sí; cada una espera su confirmación o expira sola.
  final Map<String, Timer> _temporizadoresAck = <String, Timer>{};

  /// Generación de la suscripción MQTT: cada conexión/desconexión la cambia y
  /// los callbacks de una generación anterior se descartan.
  int _generacionSuscripcion = 0;
  OrdenAck? _ultimoAck;
  String? _ultimaOrdenId;
  String? _ultimoComando;

  int _capa3Sequence = 0;
  String? _ultimoTopicoCapa3;
  Map<String, dynamic>? _ultimoPayloadCapa3;

  // ------------------------------------------------------------- getters

  /// Último tópico de Capa 3 publicado (útil para diagnóstico y pruebas).
  String? get ultimoTopicoCapa3 => _ultimoTopicoCapa3;

  /// Último sobre JSON de Capa 3 con trazabilidad (`message_id`, `sequence`, ...).
  Map<String, dynamic>? get ultimoPayloadCapa3 => _ultimoPayloadCapa3;

  /// Secuencia monótona actual de comandos/eventos Capa 3.
  int get secuenciaCapa3 => _capa3Sequence;

  EstadoConexion get conexion => _conexion;

  /// Broker que se está usando ahora mismo.
  BrokerEndpoint get broker => brokers[_indiceBroker];

  /// Índice del broker activo (0..N).
  int get indiceBroker => _indiceBroker;

  /// Lista inmutable de brokers configurados para la UI.
  List<BrokerEndpoint> get listaBrokers => brokers;

  /// Nombre corto del broker activo (`HiveMQ`, `EMQX`, `Mosquitto`).
  String get nombreBroker => broker.nombre;

  /// Host del broker activo (la pantalla lo muestra sin cambios de UI).
  String get host => broker.host;

  /// Puerto real: 1883/8884 en HiveMQ, 1883/8084 en EMQX, 1883/8081 en Mosquitto.
  int get puertoEfectivo => kIsWeb ? broker.puertoWeb : broker.puertoNativo;

  /// Intentos fallidos contra el broker actual (0, 1 o 2).
  int get intentosEnBroker => _intentosEnBroker;

  /// Última telemetría válida recibida (null hasta el primer mensaje).
  Estado? get ultimoEstado => _ultimoEstado;

  /// Últimas distancias de los ultrasónicos (null hasta el primer mensaje).
  Ultrasonido? get ultimoUltrasonido => _ultimoUltrasonido;

  /// Momento en que llegó el último mensaje (hora del teléfono).
  DateTime? get ultimoMensaje => _ultimoMensaje;

  /// Último error legible (conexión o JSON inválido).
  String? get ultimoError => _ultimoError;

  bool get conectado => _conexion == EstadoConexion.conectado;

  /// `true` si llegó telemetría hace menos de 8 s: el robot está vivo.
  bool get recibiendoDatos {
    final ultimo = _ultimoMensaje;
    if (ultimo == null) return false;
    return DateTime.now().difference(ultimo) < _limiteSinDatos;
  }

  /// Segundos desde el último mensaje (para mostrar "sin datos hace X s").
  int get segundosSinDatos {
    final ultimo = _ultimoMensaje;
    if (ultimo == null) return -1;
    return DateTime.now().difference(ultimo).inSeconds;
  }

  /// Espera del próximo reintento (para diagnóstico).
  Duration get esperaReintento => _esperaActual;

  /// Última confirmación recibida en `ordenes/ack` (null hasta la primera).
  OrdenAck? get ultimoAck => _ultimoAck;

  /// Comando de la última orden que envió esta app.
  String? get ultimoComando => _ultimoComando;

  /// `true` si la última orden de esta app todavía no tiene confirmación ni expiró.
  bool get esperandoAck {
    final id = _ultimaOrdenId;
    if (id == null) return false;
    final orden = _ordenes[id];
    if (orden == null) return false;
    return orden.confirmada == null && !orden.expirada;
  }

  /// `true` si la última orden superó [RobotMqttContract.ackTimeoutMs] sin ACK.
  bool get ackExpirado {
    final id = _ultimaOrdenId;
    if (id == null) return false;
    final orden = _ordenes[id];
    if (orden == null) return false;
    return orden.confirmada == null && orden.expirada;
  }

  /// Estado textual del ACK de la última orden (`null` si no se ha enviado ninguna).
  String? get estadoAck {
    final id = _ultimaOrdenId;
    if (id == null) return null;
    final orden = _ordenes[id];
    if (orden == null) return null;
    if (orden.confirmada != null) return 'confirmada';
    if (orden.expirada) return 'resultado desconocido';
    return 'esperando ACK';
  }

  /// Órdenes que siguen esperando su ACK (con su timeout en curso).
  int get acksPendientes => _temporizadoresAck.length;

  /// `true` si se pueden enviar órdenes (conectado al broker o en Modo Demo).
  bool get puedeEnviarOrdenes => _simulando || conectado;

  // ------------------------------------------------------------ acciones

  /// Conecta con el broker activo y se suscribe a la telemetría.
  ///
  /// No lanza excepciones: cualquier fallo deja [_conexion] en
  /// [EstadoConexion.error], guarda el motivo en [ultimoError] y programa un
  /// reintento; al segundo fallo cambia de broker.
  Future<void> conectar() async {
    if (_descartado) return;
    if (_simulando) detenerSimulacion(); // pulsar Conectar apaga el demo
    _desconexionManual = false;
    if (_conexion == EstadoConexion.conectando) return;

    final cliente = _cliente ??= _crearCliente();
    if (cliente.connectionStatus?.state == MqttConnectionState.connected) return;

    _temporizadorReintento?.cancel();
    _cambiarConexion(EstadoConexion.conectando);

    try {
      await cliente.connect();
      if (cliente.connectionStatus?.state != MqttConnectionState.connected) {
        throw StateError('${broker.nombre} no confirmó la conexión');
      }
      cliente.subscribe(topicoEstado, MqttQos.atMostOnce);
      cliente.subscribe(topicoAck, MqttQos.atLeastOnce);
      cliente.subscribe(topicoUltrasonido, MqttQos.atMostOnce);
      cliente.subscribe(topicoAlertas, MqttQos.exactlyOnce);
      cliente.subscribe(topicoRutasEstado, MqttQos.atLeastOnce);
      cliente.subscribe(topicoPedidosEstado, MqttQos.atLeastOnce);
      cliente.subscribe(topicoSensoresInercial, MqttQos.atMostOnce);
      // El stream `updates` se crea dentro de connect(): hay que escucharlo
      // aquí y no en el constructor, donde todavía es null. En cada conexión
      // el gestor de suscripciones es nuevo, así que se cancela el anterior.
      _cancelarSuscripcion();
      final int generacion = _generacionSuscripcion;
      _suscripcion = cliente.updates!.listen(
        (List<MqttReceivedMessage<MqttMessage>> eventos) {
          // Descarta mensajes encolados de una conexión ya cerrada.
          if (_descartado || generacion != _generacionSuscripcion) return;
          _procesarMensajes(eventos);
        },
      );
      _esperaActual = _esperaMinima;
      _intentosEnBroker = 0;
      _ultimoError = null;
      _cambiarConexion(EstadoConexion.conectado);
    } catch (e) {
      _registrarFallo(e);
    }
  }

  /// Cierra la conexión y desactiva los reintentos hasta el próximo [conectar].
  ///
  /// Cancela de inmediato la suscripción (un mensaje encolado no se procesa
  /// después, p. ej. ya dentro de la Demo) y resuelve las órdenes que esperaban
  /// ACK como **resultado desconocido**, para que la UI no quede colgada.
  void desconectar() {
    _desconexionManual = true;
    _temporizadorReintento?.cancel();
    _cancelarSuscripcion();
    _esperaActual = _esperaMinima;
    try {
      _cliente?.disconnect();
    } catch (_) {
      // cerrar una conexión ya cerrada no es un fallo
    }
    final bool resueltas = _resolverPendientesComoDesconocidas(
      'Desconectado antes del ACK',
    );
    final EstadoConexion previa = _conexion;
    _cambiarConexion(EstadoConexion.desconectado);
    if (resueltas && previa == EstadoConexion.desconectado && !_descartado) {
      notifyListeners();
    }
  }

  /// Cancela la suscripción MQTT y invalida sus callbacks pendientes.
  void _cancelarSuscripcion() {
    _generacionSuscripcion++;
    _suscripcion?.cancel();
    _suscripcion = null;
  }

  /// Marca como expiradas (resultado desconocido) todas las órdenes sin ACK y
  /// cancela sus timeouts. Devuelve `true` si había alguna pendiente.
  bool _resolverPendientesComoDesconocidas(String motivo) {
    _cancelarTemporizadoresAck();
    String? comando;
    for (final _OrdenEnviada o in _ordenes.values) {
      if (o.confirmada == null && !o.expirada) {
        o.expirada = true;
        comando = o.comando;
      }
    }
    if (comando == null) return false;
    _ultimoError = '$motivo de "$comando": resultado desconocido.';
    return true;
  }

  void _cancelarTemporizadoresAck() {
    for (final Timer t in _temporizadoresAck.values) {
      t.cancel();
    }
    _temporizadoresAck.clear();
  }

  /// Olvida todas las órdenes y ACK (Demo nueva o fin de la Demo).
  void _limpiarOrdenes() {
    _cancelarTemporizadoresAck();
    _ordenes.clear();
    _ultimoAck = null;
    _ultimaOrdenId = null;
    _ultimoComando = null;
  }

  /// Publica una orden en [topicoOrdenes] con QoS 1, como JSON compacto
  /// `{"id":"<uuid>","cmd":"<comando>"}`. El robot la confirma en [topicoAck].
  ///
  /// Comandos que entiende el firmware: `adelante`, `atras`, `izquierda`,
  /// `derecha`, `frenar` y `auto`.
  ///
  /// Devuelve `false` (y deja el motivo en [ultimoError]) si no hay conexión.
  /// En Modo Demo no usa la red: simula la confirmación a los 300 ms.
  bool publicarOrden(String comando) {
    if (_descartado) return false;
    if (comando != 'frenar' && !capa3.puedeMover) {
      _ultimoError =
          'Orden "$comando" bloqueada en estado ${capa3.estadoRuta.clave}.';
      notifyListeners();
      return false;
    }
    final id = const Uuid().v4();
    final json = jsonEncode(<String, String>{'id': id, 'cmd': comando});

    if (_simulando) {
      _guardarOrden(id, comando);
      _ordenesDemo++;
      // La orden actúa al instante sobre la simulación (frenar, auto, D-pad).
      // En la Pista C de la Demo el robot solo se mueve con un viaje
      // autorizado (pedido despachado o envío confirmado): fuera de eso solo
      // se acepta frenar.
      if (comando == 'frenar' || !_movimientoDemoBloqueado) {
        _pista?.aplicarOrden(comando);
      }
      _actualizarDemo(0);
      late final Timer tAck;
      tAck = Timer(const Duration(milliseconds: 300), () {
        _timersAckDemo.remove(tAck);
        _confirmarDemo(id);
      });
      _timersAckDemo.add(tAck);
      return true;
    }

    final cliente = _cliente;
    if (cliente == null ||
        cliente.connectionStatus?.state != MqttConnectionState.connected) {
      _ultimoError =
          'No se envió "$comando": la app no está conectada al broker.';
      notifyListeners();
      return false;
    }

    try {
      final contenido = MqttClientPayloadBuilder()..addString(json);
      cliente.publishMessage(
        topicoOrdenes,
        MqttQos.atLeastOnce,
        contenido.payload!,
      );
    } catch (e) {
      _ultimoError = 'No se envió "$comando": $e';
      notifyListeners();
      return false;
    }
    _guardarOrden(id, comando);
    return true;
  }

  // --------------------------------------------------- Capa 3 Operacional

  /// Construye y publica (si hay enlace activo) un sobre de Capa 3 con
  /// trazabilidad obligatoria: `message_id`, `request_id` (si aplica),
  /// `sequence` monótono, `timestamp` y `schema_version` (`2.0.0`).
  Map<String, dynamic> _publicarCapa3(
    String topico,
    Map<String, dynamic> cuerpo, {
    MqttQos qos = MqttQos.atLeastOnce,
    String? requestId,
  }) {
    final Map<String, dynamic> payload = <String, dynamic>{
      ...cuerpo,
      'message_id': const Uuid().v4(),
      if (requestId != null) 'request_id': requestId,
      'sequence': ++_capa3Sequence,
      'timestamp': DateTime.now().millisecondsSinceEpoch,
      'schema_version': RobotMqttContract.schemaVersion,
    };
    _ultimoTopicoCapa3 = topico;
    _ultimoPayloadCapa3 = Map<String, dynamic>.unmodifiable(payload);

    final cliente = _cliente;
    if (!_simulando &&
        cliente != null &&
        cliente.connectionStatus?.state == MqttConnectionState.connected) {
      try {
        final contenido = MqttClientPayloadBuilder()
          ..addString(jsonEncode(payload));
        cliente.publishMessage(topico, qos, contenido.payload!);
      } catch (e) {
        _ultimoError = 'No se publicó en $topico: $e';
      }
    }
    return payload;
  }

  void configurarTipoRutaCapa3(TipoRutaOperacional tipo) {
    if (_descartado) return;
    capa3.setTipoRuta(tipo);
    notifyListeners();
  }

  bool configurarParadaCapa3(String nombre) {
    if (_descartado) return false;
    final bool ok = capa3.configurarParada(nombre);
    notifyListeners();
    return ok;
  }

  void setEscalaRelojCapa3(int factor) {
    if (_descartado) return;
    capa3.setEscalaReloj(factor);
    notifyListeners();
  }

  ResultadoCapa3 iniciarEscaneoCapa3({bool notificar = true}) {
    final ResultadoCapa3 r = capa3.iniciarEscaneo();
    if (r.ok) {
      _publicarCapa3(topicoRutasEscaneo, <String, dynamic>{
        'accion': 'iniciar_escaneo',
        'tipo_ruta': capa3.tipoRuta.clave,
        'parada_configurada': capa3.paradaConfigurada,
        'parada_nombre': capa3.paradaNombre,
      });
    }
    if (notificar && !_descartado) notifyListeners();
    return r;
  }

  ResultadoCapa3 completarPasadaIdaCapa3() {
    final ResultadoCapa3 r = capa3.completarPasadaIda();
    if (r.ok) {
      _publicarCapa3(topicoRutasEscaneo, <String, dynamic>{
        'accion': 'finalizar',
        'fase': capa3.tipoRuta == TipoRutaOperacional.lineal ? 'ida' : 'bucle',
        'parada_configurada': capa3.paradaConfigurada,
        'escala_reloj': capa3.escalaReloj,
        'progreso_m': capa3.progresoPasadaM,
        't_sim_s': capa3.tiempoSimS,
        't_restante_s': capa3.tiempoRestanteEstimadoS,
      });
    }
    if (!_descartado) notifyListeners();
    return r;
  }

  ResultadoCapa3 confirmarReposicionamientoCapa3() {
    final ResultadoCapa3 r = capa3.confirmarReposicionamiento();
    if (r.ok) {
      _publicarCapa3(topicoRutasReposicionamiento, <String, dynamic>{
        'confirmado': true,
        'origen': 'manual_usuario',
        'tipo_ruta': capa3.tipoRuta.clave,
      });
    }
    if (!_descartado) notifyListeners();
    return r;
  }

  ResultadoCapa3 completarPasadaRetornoCapa3() {
    final ResultadoCapa3 r = capa3.completarPasadaRetorno();
    if (r.ok) {
      _publicarCapa3(topicoRutasEscaneo, <String, dynamic>{
        'accion': 'finalizar',
        'fase': 'retorno',
        'escala_reloj': capa3.escalaReloj,
        'progreso_m': capa3.progresoPasadaM,
        't_sim_s': capa3.tiempoSimS,
        't_restante_s': capa3.tiempoRestanteEstimadoS,
      });
    }
    if (!_descartado) notifyListeners();
    return r;
  }

  int registrarUsoCapa3({required bool exitoso}) {
    final int usos = capa3.registrarUsoCompletado(exitoso: exitoso);
    if (!_descartado) notifyListeners();
    return usos;
  }

  ResultadoCapa3 iniciarReescaneoParadaCapa3(String nombreParada) {
    final ResultadoCapa3 r = capa3.iniciarReescaneoParada(nombreParada);
    if (r.ok) {
      _publicarCapa3(topicoRutasEscaneo, <String, dynamic>{
        'accion': 'reescanear_parada',
        'parada_nombre': capa3.paradaNombre,
      });
    }
    if (!_descartado) notifyListeners();
    return r;
  }

  ResultadoCapa3 completarReescaneoParadaCapa3() {
    final ResultadoCapa3 r = capa3.completarReescaneoParada();
    if (r.ok) {
      _publicarCapa3(topicoRutasEscaneo, <String, dynamic>{
        'accion': 'finalizar',
        'fase': 'bucle',
        'escala_reloj': capa3.escalaReloj,
        'progreso_m': capa3.progresoPasadaM,
        't_sim_s': capa3.tiempoSimS,
        't_restante_s': capa3.tiempoRestanteEstimadoS,
      });
    }
    if (!_descartado) notifyListeners();
    return r;
  }

  ResultadoCapa3 solicitarPedidoCapa3({
    String? paradaId,
    bool conCarga = true,
    String componente = 'Kit de laboratorio',
  }) {
    final String reqId = const Uuid().v4();
    final ResultadoCapa3 r = capa3.solicitarPedido(
      paradaId: paradaId ?? capa3.paradaNombre,
      conCarga: conCarga,
      componente: componente,
      requestId: reqId,
    );
    if (r.ok) {
      _publicarCapa3(
        topicoPedidosSolicitud,
        <String, dynamic>{
          'parada_id': capa3.pedidoActivo?.paradaId ?? capa3.paradaNombre,
          'con_carga': conCarga,
          'componente': componente,
        },
        requestId: reqId,
      );
      if (_simulando) {
        capa3.despacharPedido();
        _pista?.aplicarOrden('auto');
      }
    }
    if (!_descartado) notifyListeners();
    return r;
  }

  ResultadoCapa3 cancelarPedidoSeguroCapa3({
    String motivo = 'cancelado_usuario',
  }) {
    final String reqId = capa3.pedidoActivo?.requestId ?? const Uuid().v4();
    final ResultadoCapa3 r = capa3.cancelarPedidoSeguro(motivo: motivo);
    if (r.ok) {
      _publicarCapa3(
        topicoPedidosCancelacion,
        <String, dynamic>{'motivo': motivo},
        requestId: reqId,
      );
      if (_simulando) {
        _pista?.aplicarOrden('frenar');
      }
    }
    if (!_descartado) notifyListeners();
    return r;
  }

  bool confirmarDetencionCancelacionCapa3() {
    final bool ok = capa3.confirmarDetencionCancelacion();
    if (!_descartado) notifyListeners();
    return ok;
  }

  bool completarEntregaCapa3() {
    final bool ok = capa3.completarEntregaPedido();
    if (ok && _simulando) {
      _pista?.aplicarOrden('frenar');
    }
    if (!_descartado) notifyListeners();
    return ok;
  }

  bool cerrarEntregaCapa3() {
    final bool ok = capa3.cerrarEntregaPedido();
    if (!_descartado) notifyListeners();
    return ok;
  }

  void dispararAlertaMpuDemo(AlertaMpu6050 tipo) {
    if (_descartado) return;
    capa3.dispararAlertaMpu6050(tipo);
    if (_simulando) {
      _pista?.aplicarOrden('frenar');
    }
    analitica.registrarAlerta();
    final String? clave = centroAlertas.registrarDelRobot(<String, dynamic>{
      'tipo': tipo.clave,
      'valor': tipo == AlertaMpu6050.impacto
          ? 2.8
          : (tipo == AlertaMpu6050.inclinacion ? 32.0 : 0.0),
      't': _tDemo,
    });
    if (clave != null) _contarParadas(<String>[clave]);
    notifyListeners();
  }

  bool iniciarRecuperacionManualCapa3() {
    final bool ok = capa3.iniciarRecuperacionManual();
    if (ok) {
      _publicarCapa3(topicoRutasEscaneo, <String, dynamic>{
        'accion': 'recuperacion_manual',
      });
    }
    if (!_descartado) notifyListeners();
    return ok;
  }

  bool completarRecuperacionManualCapa3({bool resetearRuta = false}) {
    final bool ok = capa3.completarRecuperacionManual(
      resetearRuta: resetearRuta,
    );
    if (ok) {
      _publicarCapa3(topicoRutasEscaneo, <String, dynamic>{
        'accion': 'reanudar_operacion',
        'resetear_ruta': resetearRuta,
      });
    }
    if (!_descartado) notifyListeners();
    return ok;
  }

  /// Cambia el broker seleccionado (HiveMQ, EMQX o Mosquitto) cuando no hay una
  /// conexión activa o en curso, actualizando el host y puerto de inmediato.
  void seleccionarBroker(int indice) {
    if (indice < 0 || indice >= brokers.length) return;
    if (_conexion == EstadoConexion.conectado ||
        _conexion == EstadoConexion.conectando) {
      return;
    }
    _temporizadorReintento?.cancel();
    _cliente = null;
    _cancelarSuscripcion();
    _indiceBroker = indice;
    _intentosEnBroker = 0;
    _esperaActual = _esperaMinima;
    _ultimoError = null;
    if (!_descartado) notifyListeners();
  }

  // ------------------------------------------- P11 alertas · P12 analítica

  /// El operador reconoce una alerta (sale del banner).
  void reconocerAlerta(String clave) {
    centroAlertas.reconocer(clave);
    if (!_descartado) notifyListeners();
  }

  /// Reconoce todas las alertas pendientes.
  void reconocerTodasLasAlertas() {
    centroAlertas.reconocerTodas();
    if (!_descartado) notifyListeners();
  }

  /// Pone la analítica y el Centro de Alertas a cero (botón "Reiniciar").
  void reiniciarSesion() {
    analitica.reiniciar();
    centroAlertas.reiniciar();
    if (!_descartado) notifyListeners();
  }

  /// Reporte CSV de la sesión (P12).
  String reporteCsv() =>
      analitica.toCsv(origen: _simulando ? 'Modo Demo' : 'MQTT ${broker.nombre}');

  /// Revisa la telemetría con el Centro de Alertas y cuenta las paradas de
  /// emergencia nuevas para la analítica.
  void _evaluarAlertas() {
    final nuevas = centroAlertas.evaluar(
      estado: _ultimoEstado,
      ultrasonido: _ultimoUltrasonido,
    );
    _contarParadas(nuevas);
  }

  void _contarParadas(Iterable<String> claves) {
    for (final c in claves) {
      if (CentroAlertas.clavesParadaEmergencia.contains(c)) {
        analitica.registrarParadaEmergencia();
      }
    }
  }

  // ------------------------------------------------------- Modo Demo

  /// `true` mientras la pantalla muestra datos simulados.
  bool get simulando => _simulando;

  /// Arranca el **Modo Demo**: corta el MQTT real y emite telemetría falsa
  /// cada 2 s. Sirve para mostrar la UI sin internet (demostración al jurado).
  ///
  /// Es idempotente: si ya estaba activo, lo reinicia desde el primer perfil.
  /// [longitudM] es el largo de la pista activa (canónica: 9,0 m).
  ///
  /// [lineal] y [puntosControlM] eligen el modelo de pista: lineal (sin
  /// vuelta a 0 m, p. ej. la Pista C de 6,0 m con PC 2,0 / 4,0 / 6,0 m) o
  /// circuito cerrado. Si [lineal] es `null`, se usa el modelo lineal solo para
  /// el largo de la pista de la Demo ([SimulacionPista.largoDemoLinealM]).
  void iniciarSimulacion({
    double longitudM = largoCanonicoM,
    bool? lineal,
    List<double>? puntosControlM,
  }) {
    if (_descartado) return;
    detenerSimulacion();  // limpia temporizador previo
    desconectar();        // apaga MQTT, la suscripción y los reintentos
    // Sesión nueva y aislada: ni órdenes/ACK ni Capa 3 de una sesión
    // conectada anterior sobreviven en la Demo.
    _limpiarOrdenes();
    _limpiarPedidosDemo();
    _ultimoError = null;
    _capa3 = Capa3OperacionalController();
    _ultimoTopicoCapa3 = null;
    _ultimoPayloadCapa3 = null;
    analitica.reiniciar();       // sesión nueva: las métricas empiezan en 0
    centroAlertas.reiniciar();
    _simulando = true;
    final bool esLineal =
        lineal ?? SimulacionPista.esLargoDemoLineal(longitudM);
    _pista = SimulacionPista(
      longitudM: longitudM,
      lineal: esLineal,
      puntosControlM: puntosControlM,
    );
    // Estado inicial explícito de la Demo: ruta lineal aprendida con Parada 1,
    // lista para pedidos y cancelación segura sin bloquear el control manual.
    capa3.setLargoM(longitudM);
    capa3.setTipoRuta(TipoRutaOperacional.lineal);
    capa3.configurarParada('PC3 / Estación 1');
    capa3.iniciarEscaneo();
    capa3.completarPasadaIda();
    capa3.confirmarReposicionamiento();
    capa3.completarPasadaRetorno();
    _ticksDemo = 0;
    _publicadosDemo = 0;
    _ordenesDemo = 0;
    _tDemo = 0;
    _actualizarDemo(0);   // primer dato inmediato
    _muestraDemo();
    _temporizadorDemo = Timer.periodic(_periodoDemo, (_) => _tickDemo());
  }

  /// Inicia un recorrido completo en circuito cerrado (vuelta completa y
  /// regreso al inicio). Si no había simulación activa, la arranca sobre la
  /// pista de [longitudM] metros.
  void iniciarRecorridoCircuito({
    double longitudM = largoCanonicoM,
    bool? lineal,
    List<double>? puntosControlM,
  }) {
    if (_descartado) return;
    final bool esLineal =
        lineal ?? SimulacionPista.esLargoDemoLineal(longitudM);
    if (!_simulando ||
        _pista == null ||
        (_pista!.longitudM - longitudM).abs() > 0.01 ||
        _pista!.lineal != esLineal) {
      iniciarSimulacion(
        longitudM: longitudM,
        lineal: esLineal,
        puntosControlM: puntosControlM,
      );
    }
    _pista?.iniciarVueltaCompleta();
    _actualizarDemo(0);
    if (!_descartado) notifyListeners();
  }

  /// Detiene el Modo Demo y reinicia explícitamente los valores de telemetría y
  /// ultrasonidos a un estado base en cero (0 %, 0.00 V, 0.0 mm, 0.00 m/s,
  /// #0, 00:00 y 0 cm 'Sin señal'), sin dejar datos residuales de la simulación.
  void detenerSimulacion() {
    _temporizadorDemo?.cancel();
    _temporizadorDemo = null;
    for (final Timer t in _timersAckDemo) {
      t.cancel();
    }
    _timersAckDemo.clear();
    final bool estabaSimulando = _simulando;
    _simulando = false;
    _pista = null;
    _ticksDemo = 0;
    _publicadosDemo = 0;
    _ordenesDemo = 0;
    _tDemo = 0;
    if (estabaSimulando) {
      _ultimoEstado = const Estado(
        numero: 0,
        modo: 'manual',
        bateria: 0,
        bateriaV: 0.0,
        ordenes: 0,
        lineaMm: 0.0,
        vIzq: 0.0,
        vDer: 0.0,
        t: 0,
      );
      _ultimoUltrasonido = Ultrasonido(
        frenteCm: 0,
        atrasCm: 0,
        llegada: DateTime.fromMillisecondsSinceEpoch(0),
        t: 0,
      );
      _ultimoMensaje = null;
      // P11/P12: la sesión simulada termina con todo en cero.
      analitica.reiniciar();
      centroAlertas.reiniciar();
      // Las órdenes y pedidos de la Demo no se arrastran a la sesión siguiente.
      _limpiarOrdenes();
      _limpiarPedidosDemo();
      if (!_descartado) notifyListeners();
    }
  }

  @override
  void dispose() {
    _descartado = true;
    _temporizadorDemo?.cancel();
    _cancelarTemporizadoresAck();
    for (final Timer t in _timersAckDemo) {
      t.cancel();
    }
    _timersAckDemo.clear();
    _temporizadorReintento?.cancel();
    _cancelarSuscripcion();
    try {
      _cliente?.disconnect();
    } catch (_) {
      // nada que hacer al liberar
    }
    super.dispose();
  }

  // ------------------------------------------------------------ internos

  MqttClient _crearCliente() {
    final actual = broker;
    // clientId nuevo en cada cliente: dos pestañas o dos intentos nunca chocan.
    final idCliente = 'ucab-app-${const Uuid().v4().substring(0, 8)}';
    final cliente = crearClienteMqtt(
      host: actual.host,
      puerto: kIsWeb ? actual.puertoWeb : actual.puertoNativo,
      id: idCliente,
      // 1 intento interno: los dos intentos por broker los cuenta el servicio.
      maxIntentos: 1,
      // wss:// normalmente; ws:// solo en el broker marcado como no seguro.
      seguro: actual.seguroWeb,
    );
    cliente.logging(on: false);
    cliente.keepAlivePeriod = 20;
    cliente.connectTimeoutPeriod = 4000;
    cliente.autoReconnect = false; // los reintentos los maneja _programarReintento
    cliente.onConnected = _alConectar;
    cliente.onDisconnected = _alDesconectar;
    return cliente;
  }

  /// Cuenta el fallo y, al segundo, salta al broker de respaldo.
  void _registrarFallo(Object e) {
    _intentosEnBroker++;
    final fallido = broker;
    final avanzar = _intentosEnBroker >= _intentosPorBroker;

    try {
      _cliente?.disconnect();
    } catch (_) {
      // el cliente podía no estar conectado
    }
    _cliente = null; // Limpiar para que el siguiente intento cree un cliente e ID nuevo

    if (avanzar) {
      _reemplazarCliente();
      _ultimoError = '${fallido.nombre}: sin respuesta tras '
          '$_intentosPorBroker intentos. Paso a ${broker.nombre}. Detalle: $e';
    } else {
      _ultimoError = '${fallido.nombre}: intento $_intentosEnBroker de '
          '$_intentosPorBroker falló. Detalle: $e';
    }

    _cambiarConexion(EstadoConexion.error);
    _programarReintento();
  }

  /// Descarta el cliente actual y avanza al siguiente broker de la lista.
  void _reemplazarCliente() {
    _cancelarSuscripcion();
    _cliente = null;
    _indiceBroker = (_indiceBroker + 1) % brokers.length;
    _intentosEnBroker = 0;
    _esperaActual = _esperaMinima;
  }

  void _alConectar() {
    _esperaActual = _esperaMinima;
    _cambiarConexion(EstadoConexion.conectado);
  }

  void _alDesconectar() {
    _cambiarConexion(EstadoConexion.desconectado);
    // Si la caída no fue pedida por el usuario, se reintenta solo.
    if (!_desconexionManual) _programarReintento();
  }

  /// Programa el próximo intento con espera creciente (3 s → 30 s).
  void _programarReintento() {
    if (_descartado || _desconexionManual) return;
    _temporizadorReintento?.cancel();

    final espera = _esperaActual;
    _esperaActual = Duration(
      milliseconds: math.min(
        _esperaActual.inMilliseconds * 2,
        _esperaMaxima.inMilliseconds,
      ),
    );

    _temporizadorReintento = Timer(espera, conectar);
  }

  void _procesarMensajes(List<MqttReceivedMessage<MqttMessage>> eventos) {
    for (final evento in eventos) {
      if (evento.topic != topicoEstado &&
          evento.topic != topicoAck &&
          evento.topic != topicoUltrasonido &&
          evento.topic != topicoAlertas &&
          evento.topic != topicoRutasEstado &&
          evento.topic != topicoPedidosEstado &&
          evento.topic != topicoSensoresInercial) {
        continue;
      }
      if (evento.payload is! MqttPublishMessage) continue;
      final publicacion = evento.payload as MqttPublishMessage;
      final texto =
          MqttPublishPayload.bytesToStringAsString(publicacion.payload.message);
      if (evento.topic == topicoEstado) {
        _decodificarEstado(texto);
      } else if (evento.topic == topicoUltrasonido) {
        _decodificarUltrasonido(texto);
      } else if (evento.topic == topicoAlertas) {
        _decodificarAlerta(texto);
      } else if (evento.topic == topicoRutasEstado) {
        _decodificarRutasEstado(texto);
      } else if (evento.topic == topicoPedidosEstado) {
        _decodificarPedidosEstado(texto);
      } else if (evento.topic == topicoSensoresInercial) {
        _decodificarSensoresInercial(texto);
      } else {
        _decodificarAck(texto);
      }
    }
  }

  void _guardarOrden(String id, String comando) {
    _ordenes[id] = _OrdenEnviada(comando: comando, envio: DateTime.now());
    while (_ordenes.length > _maxOrdenesGuardadas) {
      final String viejo = _ordenes.keys.first;
      _ordenes.remove(viejo);
      _temporizadoresAck.remove(viejo)?.cancel();
    }
    _ultimaOrdenId = id;
    _ultimoComando = comando;
    _ultimoError = null;
    // Timeout propio de esta orden: no cancela el de las anteriores.
    _temporizadoresAck[id]?.cancel();
    _temporizadoresAck[id] = Timer(
      const Duration(milliseconds: RobotMqttContract.ackTimeoutMs),
      () => _expirarAck(id),
    );
    notifyListeners();
  }

  void _expirarAck(String id) {
    _temporizadoresAck.remove(id);
    if (_descartado) return;
    final orden = _ordenes[id];
    if (orden == null || orden.confirmada != null || orden.expirada) return;
    orden.expirada = true;
    _ultimoError =
        'Sin confirmación (ACK) tras ${RobotMqttContract.ackTimeoutMs ~/ 1000} s '
        'para "${orden.comando}": resultado desconocido.';
    notifyListeners();
  }

  /// Lee una confirmación. Si la orden salió de esta app, calcula la latencia.
  void _decodificarAck(String texto) {
    try {
      final mapa = jsonDecode(texto);
      if (mapa is! Map<String, dynamic>) {
        throw const FormatException('el payload no es un objeto JSON');
      }
      final ahora = DateTime.now();
      final idAck = mapa['id']?.toString();
      final orden = _ordenes[idAck];
      final repetida = orden != null && orden.confirmada != null;
      if (orden != null && orden.confirmada == null) {
        orden.confirmada = ahora;
        orden.expirada = false;
      }
      if (idAck != null) _temporizadoresAck.remove(idAck)?.cancel();
      _ultimoAck = OrdenAck.fromJson(
        mapa,
        llegada: ahora,
        comando: orden?.comando,
        latencia: orden == null || repetida ? null : ahora.difference(orden.envio),
        propia: orden != null,
        repetida: repetida,
      );
    } catch (e) {
      _ultimoError = 'JSON inválido en $topicoAck: $e';
    }
    if (!_descartado) notifyListeners();
  }

  /// En Modo Demo, el "robot" confirma solo (sin red).
  void _confirmarDemo(String id) {
    if (_descartado) return;
    final orden = _ordenes[id];
    if (orden == null || orden.confirmada != null) return;
    final ahora = DateTime.now();
    orden.confirmada = ahora;
    orden.expirada = false;
    _temporizadoresAck.remove(id)?.cancel();
    _ultimoAck = OrdenAck(
      id: id,
      llegada: ahora,
      recibidas: _ordenes.values.where((o) => o.confirmada != null).length,
      t: _tDemo,
      comando: orden.comando,
      latencia: ahora.difference(orden.envio),
      propia: true,
      simulada: true,
    );
    notifyListeners();
  }

  // ------------------------------------------- Pedidos simulados (Demo)

  /// Pedido simulado de la Demo (`null` si no hay o fuera de la Demo).
  PedidoDemo? get pedidoDemo => _pedidoDemo;

  /// `true` si la Demo tiene una solicitud esperando la aprobación del Admin.
  bool get pedidoDemoPendiente =>
      _pedidoDemo?.estado == EstadoPedidoDemo.pendienteAprobacion;

  /// `true` si, en la pista lineal de la Demo, el robot debe seguir detenido
  /// porque no hay un viaje autorizado en curso.
  bool get _movimientoDemoBloqueado =>
      (_pista?.lineal ?? false) &&
      _pedidoDemo?.estado != EstadoPedidoDemo.enCamino;

  /// `true` si hay un envío esperando la confirmación del receptor.
  bool get envioDemoEsperando =>
      _pedidoDemo?.estado == EstadoPedidoDemo.esperandoReceptor;

  /// `true` si se puede crear una solicitud nueva (Demo activa y sin pedido en
  /// curso: el anterior está entregado o rechazado).
  bool get puedeSolicitarPedidoDemo =>
      _simulando && !(_pedidoDemo?.estado.activo ?? false);

  /// Estaciones de entrega de la pista de la Demo (m), en orden: en la
  /// Pista C, 2,0 / 4,0 / 6,0 m. Vacío fuera de la Demo.
  List<double> get estacionesPedidoDemo =>
      _pista?.puntosControlM ?? const <double>[];

  /// **User (Demo):** crea una solicitud simulada hacia la [estacion]
  /// (1-based; por defecto la META). Queda **Pendiente de aprobación** hasta
  /// que el Admin la atienda. No toca MQTT.
  bool solicitarPedidoDemo({
    String componente = 'Kit de laboratorio',
    int? estacion,
    String solicitante = 'User (Demo)',
  }) {
    if (_descartado || !puedeSolicitarPedidoDemo) return false;
    final List<double> estaciones = estacionesPedidoDemo;
    if (estaciones.isEmpty) return false;
    final int n = (estacion ?? estaciones.length).clamp(1, estaciones.length);
    // Un pedido entregado anterior se cierra en Capa 3 antes de empezar otro.
    if (capa3.estadoPedido == EstadoPedidoOperacional.entregado) {
      capa3.cerrarEntregaPedido();
    }
    _pedidoDemo = PedidoDemo(
      numero: ++_contadorPedidosDemo,
      componente: componente,
      estacion: n,
      destinoM: estaciones[n - 1],
      etiquetaDestino: etiquetaEstacionDemo(
        n,
        estaciones.length,
        estaciones[n - 1],
      ),
      solicitante: solicitante,
      estado: EstadoPedidoDemo.pendienteAprobacion,
      tipo: TipoPedidoDemo.solicitud,
    );
    notifyListeners();
    return true;
  }

  /// **Admin (Demo):** aprueba la solicitud pendiente y la despacha: pasa a
  /// **En camino**, registra el pedido en Capa 3 (SOLICITADO → EN_TRANSITO) y el
  /// robot sale por la pista hacia el destino. Devuelve `null` si se aplicó o
  /// el motivo si no (p. ej. ruta bloqueada por una alerta de seguridad).
  String? aprobarPedidoDemo() {
    final PedidoDemo? pedido = _pedidoDemo;
    if (_descartado || !_simulando || _pista == null) return 'Demo inactiva';
    if (pedido == null ||
        pedido.esEnvio ||
        pedido.estado != EstadoPedidoDemo.pendienteAprobacion) {
      return 'No hay solicitud pendiente';
    }
    return _despacharDemo(pedido);
  }

  /// **Envío (Demo):** el rol actual ([emisorAdmin]) envía una [carga] por la
  /// Pista C hasta la META. El robot **no arranca**: queda detenido en el
  /// Cuarto de Componentes en *Esperando confirmación del receptor* hasta que
  /// el otro rol confirme con [confirmarEnvioDemo]. No toca MQTT.
  bool solicitarEnvioDemo({
    required CargaEnvioDemo carga,
    required bool emisorAdmin,
    String? emisor,
  }) {
    final SimulacionPista? p = _pista;
    if (_descartado || !puedeSolicitarPedidoDemo || p == null) return false;
    final List<double> estaciones = estacionesPedidoDemo;
    if (estaciones.isEmpty) return false;
    if (capa3.estadoPedido == EstadoPedidoOperacional.entregado) {
      capa3.cerrarEntregaPedido();
    }
    final int n = estaciones.length;
    _pedidoDemo = PedidoDemo(
      numero: ++_contadorPedidosDemo,
      componente: carga.nombre,
      estacion: n,
      destinoM: estaciones[n - 1],
      etiquetaDestino: etiquetaEstacionDemo(n, n, estaciones[n - 1]),
      solicitante:
          emisor ??
          (emisorAdmin ? SesionDemoNombres.admin : SesionDemoNombres.user),
      estado: EstadoPedidoDemo.esperandoReceptor,
      tipo: TipoPedidoDemo.envio,
      emisorAdmin: emisorAdmin,
      conCarga: carga.conCarga,
    );
    p.esperarEnOrigen();
    _actualizarDemo(0);
    return true;
  }

  /// **Receptor (Demo):** confirma la recepción del envío y el robot arranca
  /// por la Pista C (0 → 2 → 4 → 6 m). [porAdmin] es el rol que confirma: debe
  /// ser el contrario al emisor. Devuelve `null` si arrancó o el motivo.
  String? confirmarEnvioDemo({required bool porAdmin}) {
    final PedidoDemo? pedido = _pedidoDemo;
    if (_descartado || !_simulando || _pista == null) return 'Demo inactiva';
    if (pedido == null ||
        !pedido.esEnvio ||
        pedido.estado != EstadoPedidoDemo.esperandoReceptor) {
      return 'No hay envío esperando confirmación';
    }
    if (porAdmin == pedido.emisorAdmin) {
      return 'Debe confirmar el receptor (el otro rol)';
    }
    return _despacharDemo(pedido);
  }

  /// **Receptor (Demo):** no acepta el envío; el robot sigue en el origen.
  bool cancelarEnvioDemo() {
    final PedidoDemo? pedido = _pedidoDemo;
    if (_descartado ||
        pedido == null ||
        !pedido.esEnvio ||
        pedido.estado != EstadoPedidoDemo.esperandoReceptor) {
      return false;
    }
    _pedidoDemo = pedido.conEstado(EstadoPedidoDemo.cancelado);
    notifyListeners();
    return true;
  }

  /// Registra el viaje en el modelo local de Capa 3 (SOLICITADO → EN_TRANSITO)
  /// y arranca el robot hacia la estación del pedido o envío.
  String? _despacharDemo(PedidoDemo pedido) {
    final SimulacionPista p = _pista!;
    // Solo el modelo local de Capa 3: en la Demo no se publica nada.
    final ResultadoCapa3 r = capa3.solicitarPedido(
      paradaId: pedido.etiquetaDestino,
      conCarga: pedido.conCarga,
      componente: pedido.componente,
      requestId: 'demo-${pedido.numero}',
    );
    if (!r.ok || !capa3.despacharPedido().ok) {
      if (r.ok) capa3.cancelarPedidoSeguro();
      notifyListeners();
      return 'La ruta no está operativa (revisa las alertas de seguridad)';
    }
    p.iniciarEntrega(pedido.destinoM);
    _pedidoDemo = pedido.conEstado(EstadoPedidoDemo.enCamino);
    _actualizarDemo(0);
    return null;
  }

  /// **Admin (Demo):** rechaza la solicitud pendiente y libera el flujo.
  bool rechazarPedidoDemo() {
    final PedidoDemo? pedido = _pedidoDemo;
    if (_descartado ||
        pedido == null ||
        pedido.esEnvio ||
        pedido.estado != EstadoPedidoDemo.pendienteAprobacion) {
      return false;
    }
    _pedidoDemo = pedido.conEstado(EstadoPedidoDemo.rechazado);
    notifyListeners();
    return true;
  }

  /// Descarta el pedido terminado (entregado o rechazado) para empezar otro.
  bool descartarPedidoDemo() {
    final PedidoDemo? pedido = _pedidoDemo;
    if (_descartado || pedido == null || pedido.estado.activo) return false;
    if (capa3.estadoPedido == EstadoPedidoOperacional.entregado) {
      capa3.cerrarEntregaPedido();
    }
    _pedidoDemo = null;
    notifyListeners();
    return true;
  }

  /// Reinicia la Demo limpiamente (misma pista, sin pedidos ni órdenes).
  void reiniciarDemo() {
    final SimulacionPista? p = _pista;
    if (_descartado || !_simulando || p == null) return;
    iniciarSimulacion(longitudM: p.longitudM, lineal: p.lineal);
  }

  /// Marca **Entregado** cuando el robot llega al destino del pedido en curso.
  void _revisarEntregaDemo(SimulacionPista p) {
    final PedidoDemo? pedido = _pedidoDemo;
    if (pedido == null || pedido.estado != EstadoPedidoDemo.enCamino) return;
    if (capa3.estadoPedido != EstadoPedidoOperacional.enTransito) {
      // La Capa 3 sacó el pedido de tránsito (alerta MPU-6050 → cancelación
      // segura): el pedido de la Demo no queda colgado "En camino".
      if (capa3.estadoPedido == EstadoPedidoOperacional.cancelacionSegura) {
        capa3.confirmarDetencionCancelacion();
      }
      _pedidoDemo = pedido.conEstado(EstadoPedidoDemo.canceladoSeguridad);
      return;
    }
    if (!p.llegoA(pedido.destinoM)) return;
    capa3.completarEntregaPedido();
    // Se queda en el destino (sin seguir a la siguiente estación).
    p.aplicarOrden('frenar');
    _pedidoDemo = pedido.conEstado(EstadoPedidoDemo.entregado);
  }

  void _limpiarPedidosDemo() {
    _pedidoDemo = null;
    _contadorPedidosDemo = 0;
  }

  /// Simulación física del Modo Demo (`null` fuera del demo): robot sobre un
  /// circuito cerrado con destino, obstáculo, batería y órdenes. Solo lectura
  /// para la UI; el destino se cambia con [elegirDestinoDemo].
  SimulacionPista? get pista => _pista;

  /// Cambia el destino de la misión simulada (solo existe en el Modo Demo: el
  /// firmware no recibe destinos).
  void elegirDestinoDemo(DestinoPista destino) {
    final p = _pista;
    if (_descartado || !_simulando || p == null) return;
    p.elegirDestino(destino);
    notifyListeners();
  }

  /// Un paso del temporizador del demo (250 ms).
  void _tickDemo() {
    if (_descartado || !_simulando) return;
    _actualizarDemo(_periodoDemo.inMilliseconds / 1000);
    _ticksDemo++;
    if (_ticksDemo % _ticksPorMuestra == 0) _muestraDemo();
  }

  /// Avanza la simulación [dt] s y refresca el estado y los ultrasonidos que
  /// ve la UI. Aplica la MISMA regla de seguridad del firmware y del P10: con
  /// obstáculo frontal < 20 cm las ruedas quedan en 0 y el estado lleva el
  /// motivo en `parada`. Evalúa el Centro de Alertas (P11) en cada paso.
  void _actualizarDemo(double dt) {
    final p = _pista;
    if (_descartado || !_simulando || p == null) return;
    if (dt > 0) {
      capa3.avanzarReloj(dt);
      if (capa3.puedeMover) {
        p.avanzar(dt);
      }
      _revisarEntregaDemo(p);
    }
    _tDemo += (dt * 1000).round();
    final ahora = DateTime.now();
    _ultimoEstado = p.estado(
      numero: 9000 + _publicadosDemo,
      ordenes: _ordenesDemo,
      tMs: _tDemo,
    );
    _ultimoUltrasonido = p.ultrasonido(llegada: ahora, tMs: _tDemo);
    _evaluarAlertas();
    _ultimoMensaje = ahora;
    _ultimoError = null;
    notifyListeners();
  }

  /// Registra una muestra de la sesión (P12) con el estado y ultrasonido
  /// actuales: una cada 2 s, como los paquetes reales del robot.
  void _muestraDemo() {
    final e = _ultimoEstado;
    final u = _ultimoUltrasonido;
    if (e == null || u == null) return;
    _publicadosDemo++;
    final ahora = DateTime.now();
    analitica.registrarUltrasonido(u, ahora: ahora);
    analitica.registrarEstado(e, ahora: ahora);
  }

  /// Solo para pruebas: avanza el Modo Demo 2 s (8 pasos de 250 ms) y registra
  /// una muestra, sin esperar al temporizador.
  @visibleForTesting
  void debugEmitirPasoDemo() {
    for (int i = 0; i < _ticksPorMuestra; i++) {
      _tickDemo();
    }
  }

  /// Lee una alerta del robot (`robot/alertas`, QoS 2) y la pasa al Centro de
  /// Alertas (P11). Si activa una parada de emergencia, la cuenta (P12).
  void _decodificarAlerta(String texto) {
    try {
      final mapa = jsonDecode(texto);
      if (mapa is! Map<String, dynamic>) {
        throw const FormatException('el payload no es un objeto JSON');
      }
      analitica.registrarAlerta();
      final clave = centroAlertas.registrarDelRobot(mapa);
      if (clave != null) _contarParadas(<String>[clave]);
      if (capa3.procesarAlertaMpuJson(mapa) && _simulando) {
        _pista?.aplicarOrden('frenar');
      }
    } catch (e) {
      _ultimoError = 'JSON inválido en $topicoAlertas: $e';
    }
    if (!_descartado) notifyListeners();
  }

  /// Decodifica `rutas/estado` (QoS 1, retained), descartando obsoletos por `timestamp`.
  void _decodificarRutasEstado(String texto) {
    try {
      final mapa = jsonDecode(texto);
      if (mapa is! Map<String, dynamic>) {
        throw const FormatException('el payload no es un objeto JSON');
      }
      capa3.procesarRutasEstadoJson(mapa);
    } catch (e) {
      _ultimoError = 'JSON inválido en $topicoRutasEstado: $e';
    }
    if (!_descartado) notifyListeners();
  }

  /// Decodifica `pedidos/estado` (QoS 1, retained), descartando obsoletos por `timestamp`.
  void _decodificarPedidosEstado(String texto) {
    try {
      final mapa = jsonDecode(texto);
      if (mapa is! Map<String, dynamic>) {
        throw const FormatException('el payload no es un objeto JSON');
      }
      capa3.procesarPedidosEstadoJson(mapa);
    } catch (e) {
      _ultimoError = 'JSON inválido en $topicoPedidosEstado: $e';
    }
    if (!_descartado) notifyListeners();
  }

  /// Decodifica telemetría continua QoS 0 de `sensores/inercial` (MPU-6050).
  void _decodificarSensoresInercial(String texto) {
    try {
      final mapa = jsonDecode(texto);
      if (mapa is! Map<String, dynamic>) {
        throw const FormatException('el payload no es un objeto JSON');
      }
      capa3.procesarSensoresInercialJson(mapa);
      if (capa3.estadoRuta == EstadoRutaOperacional.errorSeguridad &&
          _simulando) {
        _pista?.aplicarOrden('frenar');
      }
    } catch (e) {
      _ultimoError = 'JSON inválido en $topicoSensoresInercial: $e';
    }
    if (!_descartado) notifyListeners();
  }

  /// Solo para pruebas: marca la conexión como **establecida** sin red (la
  /// operación real enciende el mini-mapa y los controles con ella).
  @visibleForTesting
  void debugMarcarConectado() {
    _desconexionManual = false;
    _cambiarConexion(EstadoConexion.conectado);
  }

  @visibleForTesting
  void debugProcesarRutasEstado(String json) => _decodificarRutasEstado(json);

  @visibleForTesting
  void debugProcesarPedidosEstado(String json) => _decodificarPedidosEstado(json);

  @visibleForTesting
  void debugProcesarSensoresInercial(String json) =>
      _decodificarSensoresInercial(json);

  @visibleForTesting
  void debugProcesarAlertaMpu(String json) => _decodificarAlerta(json);

  /// Solo para pruebas: registra una orden pendiente para verificar el timeout de ACK.
  @visibleForTesting
  String debugRegistrarOrdenPendiente(String comando) {
    final id = const Uuid().v4();
    _guardarOrden(id, comando);
    return id;
  }

  /// Solo para pruebas: inyecta un payload JSON en `ordenes/ack`.
  @visibleForTesting
  void debugProcesarAck(String json) => _decodificarAck(json);

  /// Guarda las últimas distancias de los ultrasónicos. No toca el Modo Demo
  /// ni el estado general: es un tópico aparte.
  void _decodificarUltrasonido(String texto) {
    try {
      final mapa = jsonDecode(texto);
      if (mapa is! Map<String, dynamic>) {
        throw const FormatException('el payload no es un objeto JSON');
      }
      _ultimoUltrasonido = Ultrasonido.fromJson(mapa);
      analitica.registrarUltrasonido(_ultimoUltrasonido!);
      _evaluarAlertas();
    } catch (e) {
      _ultimoError = 'JSON inválido en $topicoUltrasonido: $e';
    }
    if (!_descartado) notifyListeners();
  }

  void _decodificarEstado(String texto) {
    // Al recibir telemetría real en el tópico, desactiva automáticamente el Modo Demo
    if (_simulando) {
      detenerSimulacion();
    }
    try {
      final mapa = jsonDecode(texto);
      if (mapa is! Map<String, dynamic>) {
        throw const FormatException('el payload no es un objeto JSON');
      }
      _ultimoEstado = Estado.fromJson(mapa);
      _ultimoMensaje = DateTime.now();
      _ultimoError = null;
      analitica.registrarEstado(_ultimoEstado!);
      _evaluarAlertas();
    } catch (e) {
      _ultimoError = 'JSON inválido en $topicoEstado: $e';
    }
    if (!_descartado) notifyListeners();
  }

  void _cambiarConexion(EstadoConexion nuevo) {
    if (_conexion == nuevo) return;
    _conexion = nuevo;
    if (!_descartado) notifyListeners();
  }
}

/// Orden enviada por esta app, esperando (o ya con) su confirmación.
class _OrdenEnviada {
  _OrdenEnviada({required this.comando, required this.envio});

  final String comando;
  final DateTime envio;
  DateTime? confirmada;
  bool expirada = false;
}
