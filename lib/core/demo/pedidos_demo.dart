import 'simulacion_pista.dart';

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

/// Destinos de entrega posibles en la Pista C (no tiene sentido entregar en el
/// Cuarto de Componentes, que es el origen).
const List<DestinoPista> destinosPedidoDemo = <DestinoPista>[
  DestinoPista.puntoControl,
  DestinoPista.laboratorio1,
];

/// Solicitud de pedido simulada (solo Modo Demo, en memoria).
class PedidoDemo {
  const PedidoDemo({
    required this.numero,
    required this.componente,
    required this.destino,
    required this.solicitante,
    required this.estado,
  });

  /// Número correlativo dentro de la sesión Demo (`#1`, `#2`, ...).
  final int numero;
  final String componente;
  final DestinoPista destino;

  /// Nombre de quien lo pidió (`User (Demo)`).
  final String solicitante;
  final EstadoPedidoDemo estado;

  PedidoDemo conEstado(EstadoPedidoDemo nuevo) => PedidoDemo(
    numero: numero,
    componente: componente,
    destino: destino,
    solicitante: solicitante,
    estado: nuevo,
  );
}
