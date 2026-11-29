/// Estado de una solicitud de pedido **simulada** (solo Modo Demo).
///
/// Es una capa de presentación encima de la Máquina de Pedidos de Capa 3
/// (cuyos estados están fijados por el contrato MQTT): añade la aprobación del
/// Admin, que en la Demo se representa en la propia app y nunca viaja al broker.
enum EstadoPedidoDemo {
  pendienteAprobacion('Pendiente de aprobación'),

  /// Envío creado: el robot espera en el origen a que el receptor (el otro
  /// rol) confirme la recepción antes de arrancar.
  esperandoReceptor('Esperando confirmación del receptor'),
  enCamino('En camino'),
  entregado('Entregado'),
  rechazado('Rechazado'),

  /// El receptor no aceptó el envío.
  cancelado('Cancelado'),

  /// Una alerta de seguridad (MPU-6050) detuvo el viaje en curso.
  canceladoSeguridad('Cancelado por seguridad');

  const EstadoPedidoDemo(this.etiqueta);

  /// Texto visible en la interfaz.
  final String etiqueta;

  /// `true` mientras el pedido ocupa el flujo (no se puede crear otro).
  bool get activo =>
      this == pendienteAprobacion || this == esperandoReceptor || this == enCamino;
}

/// Tipo de viaje simulado de la Demo. Solo hay **uno** activo a la vez.
enum TipoPedidoDemo {
  /// El User pide componentes y el Admin aprueba y despacha.
  solicitud,

  /// Un rol envía una carga por la Pista C y el otro rol (receptor) confirma
  /// la recepción antes de que el robot arranque.
  envio,
}

/// Carga de un envío por la Pista C (tarjeta **RECORRIDO** de la Demo).
class CargaEnvioDemo {
  const CargaEnvioDemo(this.nombre, this.detalle, {this.conCarga = true});

  final String nombre;
  final String detalle;

  /// `false` para el viaje vacío (posicionamiento).
  final bool conCarga;
}

/// Opciones de carga: viaje vacío + 3 cargas básicas del laboratorio.
const List<CargaEnvioDemo> cargasEnvioDemo = <CargaEnvioDemo>[
  CargaEnvioDemo('Sin carga', 'Viaje vacío / posicionamiento', conCarga: false),
  CargaEnvioDemo(
    'Componentes electrónicos',
    'Resistencias, sensores y módulos',
  ),
  CargaEnvioDemo('Cables / Protoboard', 'Jumpers, cables y protoboards'),
  CargaEnvioDemo('Herramientas / Multímetro', 'Multímetro y herramientas'),
];

/// Componentes / kits de selección rápida para la Demo.
const List<String> componentesDemo = <String>[
  'Kit de laboratorio',
  'Multímetro',
  'Protoboard + cables',
  'Kit Arduino',
];

/// Etiqueta de la estación [numero] (1-based) de [total] a [metros] m de la
/// Pista C: `Estación 1 · PC1 (2,0 m)`, ..., `META · PC3 (6,0 m)`.
String etiquetaEstacionDemo(int numero, int total, double metros) {
  final String m = metros.toStringAsFixed(1).replaceAll('.', ',');
  return numero >= total
      ? 'META · PC$numero ($m m)'
      : 'Estación $numero · PC$numero ($m m)';
}

/// Solicitud de pedido simulada (solo Modo Demo, en memoria).
class PedidoDemo {
  const PedidoDemo({
    required this.numero,
    required this.componente,
    required this.estacion,
    required this.destinoM,
    required this.etiquetaDestino,
    required this.solicitante,
    required this.estado,
    this.tipo = TipoPedidoDemo.solicitud,
    this.emisorAdmin = false,
    this.conCarga = true,
  });

  /// Solicitud de pedido (User → Admin) o envío con confirmación del receptor.
  final TipoPedidoDemo tipo;

  /// `true` si lo creó la cuenta Admin (Demo); el receptor es el otro rol.
  final bool emisorAdmin;

  /// `false` en un envío **Sin carga**.
  final bool conCarga;

  bool get esEnvio => tipo == TipoPedidoDemo.envio;

  /// Número correlativo dentro de la sesión Demo (`#1`, `#2`, ...).
  final int numero;
  /// Componente pedido o, en un envío, la carga elegida.
  final String componente;

  /// Estación de destino (1-based): en la Pista C, 1 = PC1 (2 m),
  /// 2 = PC2 (4 m) y 3 = PC3 / META (6 m).
  final int estacion;

  /// Posición de la estación de destino sobre la pista (m).
  final double destinoM;

  /// Texto de la estación de destino (`Estación 2 · PC2 (4,0 m)`).
  final String etiquetaDestino;

  /// Nombre de quien lo pidió o envió (`User (Demo)`, `Admin (Demo)`).
  final String solicitante;
  final EstadoPedidoDemo estado;

  PedidoDemo conEstado(EstadoPedidoDemo nuevo) => PedidoDemo(
    numero: numero,
    componente: componente,
    estacion: estacion,
    destinoM: destinoM,
    etiquetaDestino: etiquetaDestino,
    solicitante: solicitante,
    estado: nuevo,
    tipo: tipo,
    emisorAdmin: emisorAdmin,
    conCarga: conCarga,
  );
}

/// Nombres de las cuentas de la Demo (iguales a los de `SesionLocal`).
abstract final class SesionDemoNombres {
  static const String admin = 'Admin (Demo)';
  static const String user = 'User (Demo)';
}
