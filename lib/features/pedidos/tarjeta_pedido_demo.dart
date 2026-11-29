import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/demo/pedidos_demo.dart';
import '../../core/demo/simulacion_pista.dart';
import '../../core/mqtt/mqtt_service.dart';
import '../../core/theme/cockpit_theme.dart';
import '../auth/sesion_local.dart';
import '../telemetria/cockpit_ui.dart';

/// Color del estado de un pedido simulado.
Color colorEstadoPedidoDemo(EstadoPedidoDemo e) => switch (e) {
  EstadoPedidoDemo.pendienteAprobacion => CockpitColors.warning,
  EstadoPedidoDemo.esperandoReceptor => CockpitColors.warning,
  EstadoPedidoDemo.enCamino => CockpitColors.primary,
  EstadoPedidoDemo.entregado => CockpitColors.ok,
  EstadoPedidoDemo.rechazado => CockpitColors.error,
  EstadoPedidoDemo.cancelado => CockpitColors.error,
  EstadoPedidoDemo.canceladoSeguridad => CockpitColors.hazard,
};

/// **Solicitud de pedido simulada (solo Modo Demo).**
///
/// * **User (Demo):** elige componente/kit y destino (o usa el pedido rápido)
///   y envía; queda *Pendiente de aprobación* con un aviso para cambiar a Admin.
/// * **Admin (Demo):** ve la solicitud con un badge de pendiente y la
///   **aprueba y despacha** (el robot sale por la Pista C) o la **rechaza**.
/// * **Ambos:** siguen el estado en vivo (*En camino* → *Entregado*) y al
///   terminar pueden crear otro pedido o reiniciar la Demo.
///
/// Todo vive en `MqttService` (estado local de la Demo): nada se publica en
/// el broker MQTT.
class TarjetaPedidoDemo extends StatefulWidget {
  const TarjetaPedidoDemo({super.key});

  @override
  State<TarjetaPedidoDemo> createState() => _TarjetaPedidoDemoState();
}

class _TarjetaPedidoDemoState extends State<TarjetaPedidoDemo> {
  String _componente = componentesDemo.first;

  /// Estación elegida (1-based); `null` = la META (última).
  int? _estacion;
  String? _aviso;

  void _solicitar(MqttService s, SesionLocal sesion, {bool rapido = false}) {
    final bool ok = s.solicitarPedidoDemo(
      componente: rapido ? componentesDemo.first : _componente,
      estacion: rapido ? null : _estacion,
      solicitante: sesion.nombre.isEmpty ? 'User (Demo)' : sesion.nombre,
    );
    setState(() => _aviso = ok ? null : 'Ya hay un pedido en curso.');
  }

  void _aprobar(MqttService s) {
    final String? motivo = s.aprobarPedidoDemo();
    setState(() => _aviso = motivo);
  }

  @override
  Widget build(BuildContext context) {
    final MqttService s = context.watch<MqttService>();
    final SesionLocal sesion = context.watch<SesionLocal>();
    final bool admin = sesion.rol == RolUsuario.administrador;
    final PedidoDemo? actual = s.pedidoDemo;
    // Un único viaje activo: si es un envío (tarjeta RECORRIDO), aquí solo se
    // informa; un envío terminado no bloquea nuevas solicitudes.
    final bool envioActivo =
        actual != null && actual.esEnvio && actual.estado.activo;
    final PedidoDemo? pedido = actual != null && !actual.esEnvio
        ? actual
        : null;
    final bool pendiente = s.pedidoDemoPendiente;

    return CockpitCard(
      key: const Key('pedido-demo'),
      borde: pendiente && admin
          ? CockpitColors.warning.withValues(alpha: 0.7)
          : CockpitColors.primary.withValues(alpha: 0.35),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SectionLabel(
            icono: Icons.inventory_2_outlined,
            etiqueta: admin ? 'Solicitudes de pedido' : 'Solicitar pedido',
            trailing: pendiente && admin
                ? const StatusPill(
                    key: Key('pedido-demo-badge'),
                    texto: '1 PENDIENTE',
                    color: CockpitColors.warning,
                  )
                : const StatusPill(
                    texto: 'DEMO',
                    color: CockpitColors.secondary,
                    punto: false,
                  ),
          ),
          const SizedBox(height: 10),
          if (envioActivo)
            Text(
              'Hay un envío en curso en Recorrido. Las solicitudes se '
              'habilitan al terminarlo.',
              key: const Key('pedido-demo-ocupado'),
              style: CockpitText.bodySm.copyWith(
                color: CockpitColors.onSurfaceVariant,
              ),
            )
          else if (pedido == null)
            admin ? _sinSolicitudesAdmin() : _formulario(s, sesion)
          else ...<Widget>[
            ResumenViajeDemo(servicio: s, pedido: pedido),
            const SizedBox(height: 12),
            ..._acciones(s, sesion, pedido, admin),
          ],
          if (_aviso != null) ...<Widget>[
            const SizedBox(height: 8),
            Text(
              _aviso!,
              key: const Key('pedido-demo-error'),
              style: CockpitText.bodySm.copyWith(color: CockpitColors.error),
            ),
          ],
        ],
      ),
    );
  }

  Widget _sinSolicitudesAdmin() => Text(
    'Sin solicitudes pendientes. Cambia a User (Demo) desde tu Perfil para '
    'crear una.',
    key: const Key('pedido-demo-vacio'),
    style: CockpitText.bodySm.copyWith(color: CockpitColors.onSurfaceVariant),
  );

  Widget _formulario(MqttService s, SesionLocal sesion) {
    final bool puede = s.puedeSolicitarPedidoDemo;
    final List<double> estaciones = s.estacionesPedidoDemo;
    final int elegida = (_estacion ?? estaciones.length).clamp(
      1,
      estaciones.isEmpty ? 1 : estaciones.length,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _subtitulo('Componente o kit'),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: <Widget>[
            for (int i = 0; i < componentesDemo.length; i++)
              ChoiceChip(
                key: Key('pedido-demo-componente-$i'),
                label: Text(componentesDemo[i]),
                selected: _componente == componentesDemo[i],
                materialTapTargetSize: MaterialTapTargetSize.padded,
                onSelected: (_) =>
                    setState(() => _componente = componentesDemo[i]),
              ),
          ],
        ),
        const SizedBox(height: 10),
        _subtitulo('Destino en Pista C'),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: <Widget>[
            for (int n = 1; n <= estaciones.length; n++)
              ChoiceChip(
                key: Key('pedido-demo-estacion-$n'),
                label: Text(
                  etiquetaEstacionDemo(n, estaciones.length, estaciones[n - 1]),
                ),
                selected: elegida == n,
                materialTapTargetSize: MaterialTapTargetSize.padded,
                onSelected: (_) => setState(() => _estacion = n),
              ),
          ],
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          key: const Key('pedido-demo-solicitar'),
          onPressed: puede ? () => _solicitar(s, sesion) : null,
          icon: const Icon(Icons.send_outlined, size: 18),
          label: const Text('Enviar solicitud'),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          key: const Key('pedido-demo-rapido'),
          onPressed: puede ? () => _solicitar(s, sesion, rapido: true) : null,
          icon: const Icon(Icons.bolt, size: 18),
          label: const Text('Pedido rápido · Kit a la META'),
        ),
      ],
    );
  }

  Widget _subtitulo(String t) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Text(
      t.toUpperCase(),
      style: CockpitText.telemetrySm.copyWith(
        color: CockpitColors.onSurfaceVariant,
      ),
    ),
  );

  List<Widget> _acciones(
    MqttService s,
    SesionLocal sesion,
    PedidoDemo pedido,
    bool admin,
  ) {
    switch (pedido.estado) {
      case EstadoPedidoDemo.pendienteAprobacion:
        if (admin) {
          return <Widget>[
            FilledButton.icon(
              key: const Key('pedido-demo-aprobar'),
              onPressed: () => _aprobar(s),
              icon: const Icon(Icons.local_shipping_outlined, size: 18),
              label: const Text('Aprobar y despachar'),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              key: const Key('pedido-demo-rechazar'),
              style: OutlinedButton.styleFrom(
                foregroundColor: CockpitColors.error,
              ),
              onPressed: s.rechazarPedidoDemo,
              icon: const Icon(Icons.block, size: 18),
              label: const Text('Rechazar'),
            ),
          ];
        }
        return <Widget>[
          Container(
            key: const Key('pedido-demo-aviso-admin'),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: CockpitColors.warning.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(CockpitRadius.md),
              border: Border.all(
                color: CockpitColors.warning.withValues(alpha: 0.35),
              ),
            ),
            child: Text(
              'Solicitud enviada. Cambia al rol Admin para aprobarla y '
              'despachar el robot.',
              style: CockpitText.bodySm.copyWith(color: CockpitColors.warning),
            ),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            key: const Key('pedido-demo-cambiar-admin'),
            onPressed: () => sesion.cambiarCuentaDemo(admin: true),
            icon: const Icon(Icons.swap_horiz, size: 18),
            label: const Text('Cambiar a Admin (Demo)'),
          ),
        ];
      case EstadoPedidoDemo.enCamino:
        return <Widget>[
          Text(
            'El robot va por la Pista C hacia el destino.',
            style: CockpitText.bodySm.copyWith(
              color: CockpitColors.onSurfaceVariant,
            ),
          ),
        ];
      case EstadoPedidoDemo.esperandoReceptor:
        return const <Widget>[];
      case EstadoPedidoDemo.entregado:
      case EstadoPedidoDemo.rechazado:
      case EstadoPedidoDemo.cancelado:
      case EstadoPedidoDemo.canceladoSeguridad:
        return <Widget>[
          FilledButton.icon(
            key: const Key('pedido-demo-nuevo'),
            onPressed: () {
              s.descartarPedidoDemo();
              setState(() => _aviso = null);
            },
            icon: const Icon(Icons.add, size: 18),
            label: const Text('Nuevo pedido'),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            key: const Key('pedido-demo-reiniciar'),
            onPressed: () {
              s.reiniciarDemo();
              setState(() => _aviso = null);
            },
            icon: const Icon(Icons.restart_alt, size: 18),
            label: const Text('Reiniciar Demo'),
          ),
        ];
    }
  }
}

/// Resumen de un viaje simulado de la Demo (pedido o envío): número, carga,
/// estado, destino y, en marcha, el progreso del robot por la Pista C.
class ResumenViajeDemo extends StatelessWidget {
  const ResumenViajeDemo({
    super.key,
    required this.servicio,
    required this.pedido,
    this.prefijo = 'pedido-demo',
  });

  final MqttService servicio;
  final PedidoDemo pedido;

  /// Prefijo de las claves (`pedido-demo` o `envio`).
  final String prefijo;

  @override
  Widget build(BuildContext context) {
    final MqttService s = servicio;
    final Color color = colorEstadoPedidoDemo(pedido.estado);
    final SimulacionPista? p = s.pista;
    final double destinoM = pedido.destinoM;
    final double progreso = switch (pedido.estado) {
      EstadoPedidoDemo.entregado => 1.0,
      EstadoPedidoDemo.enCamino when p != null && destinoM > 0 =>
        (p.posicionM / destinoM).clamp(0.0, 1.0),
      _ => 0.0,
    };
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: CockpitColors.surfaceContainer,
        borderRadius: BorderRadius.circular(CockpitRadius.md),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  pedido.esEnvio
                      ? 'Envío #${pedido.numero} · ${pedido.componente}'
                      : 'Pedido #${pedido.numero} · ${pedido.componente}',
                  style: CockpitText.bodyMd.copyWith(
                    color: CockpitColors.onSurface,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              StatusPill(
                key: Key('$prefijo-estado'),
                texto: pedido.estado.etiqueta.toUpperCase(),
                color: color,
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            pedido.esEnvio
                ? 'Destino: ${pedido.etiquetaDestino} · envía '
                      '${pedido.solicitante} · recibe '
                      '${pedido.emisorAdmin ? SesionDemoNombres.user : SesionDemoNombres.admin}'
                : 'Destino: ${pedido.etiquetaDestino} · '
                      'por ${pedido.solicitante}',
            style: CockpitText.bodySm.copyWith(
              color: CockpitColors.onSurfaceVariant,
            ),
          ),
          if (pedido.estado == EstadoPedidoDemo.enCamino ||
              pedido.estado == EstadoPedidoDemo.entregado) ...<Widget>[
            const SizedBox(height: 10),
            ProgressTrack(
              key: Key('$prefijo-progreso'),
              fraccion: progreso,
              color: color,
            ),
            const SizedBox(height: 4),
            Text(
              pedido.estado == EstadoPedidoDemo.entregado
                  ? 'Entregado en ${pedido.etiquetaDestino}'
                  : 'Robot en ${(p?.posicionM ?? 0).toStringAsFixed(2).replaceAll('.', ',')} m '
                        'de ${destinoM.toStringAsFixed(1).replaceAll('.', ',')} m '
                        '· ${(progreso * 100).round()} %',
              key: Key('$prefijo-avance'),
              style: CockpitText.telemetrySm.copyWith(color: color),
            ),
          ],
        ],
      ),
    );
  }
}
