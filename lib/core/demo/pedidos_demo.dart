/// Estado de una solicitud de pedido **simulada** (solo Modo Demo).
///
/// Es una capa de presentación encima de la Máquina de Pedidos de Capa 3
/// (cuyos estados están fijados por el contrato MQTT): añade la aprobación del
/// Admin, que en la Demo se representa en la propia app y nunca viaja al broker.
enum EstadoPedidoDemo {
  pendienteAprobacion('Pendiente de aprobación'),
  enCamino('En camino'),
  entregado('Entregado'),
  rechazado('Rechazado'),

  /// Una alerta de seguridad (MPU-6050) detuvo el viaje en curso.
  canceladoSeguridad('Cancelado por seguridad');

  const EstadoPedidoDemo(this.etiqueta);

  /// Texto visible en la interfaz.
  final String etiqueta;

  /// `true` mientras el pedido ocupa el flujo (no se puede crear otro).
  bool get activo => this == pendienteAprobacion || this == enCamino;
}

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
  });

  /// Número correlativo dentro de la sesión Demo (`#1`, `#2`, ...).
  final int numero;
  final String componente;

  /// Estación de destino (1-based): en la Pista C, 1 = PC1 (2 m),
  /// 2 = PC2 (4 m) y 3 = PC3 / META (6 m).
  final int estacion;

  /// Posición de la estación de destino sobre la pista (m).
  final double destinoM;

  /// Texto de la estación de destino (`Estación 2 · PC2 (4,0 m)`).
  final String etiquetaDestino;

  /// Nombre de quien lo pidió (`User (Demo)`).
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
  );
}
