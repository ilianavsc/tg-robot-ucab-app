import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/demo/pedidos_demo.dart';
import '../../core/mqtt/mqtt_service.dart';
import '../../core/theme/cockpit_theme.dart';
import '../auth/sesion_local.dart';
import '../telemetria/cockpit_ui.dart';
import 'tarjeta_pedido_demo.dart';

/// Tarjeta **RECORRIDO** de la Demo (Pista C): envío con carga y confirmación
/// del receptor.
///
/// 1. El rol actual elige **qué se envía** (obligatorio): *Sin carga* o una de
///    las cargas básicas del laboratorio.
/// 2. Al pulsar **Iniciar recorrido** el robot **no arranca**: queda en el
///    Cuarto de Componentes en *Esperando confirmación del receptor*.
/// 3. El receptor es el **otro rol**: al cambiar de cuenta ve **Confirmar
///    envío / Aceptar recepción** o **Cancelar**. Solo al confirmar, el robot
///    recorre la Pista C (0 → 2 → 4 → 6 m) con la carga hasta la META.
///
/// Comparte el único viaje activo de la Demo con la tarjeta de solicitudes de
/// pedido: mientras uno está en curso, el otro queda bloqueado. Nada se
/// publica en MQTT.
class TarjetaEnvioDemo extends StatefulWidget {
  const TarjetaEnvioDemo({super.key});

  @override
  State<TarjetaEnvioDemo> createState() => _TarjetaEnvioDemoState();
}

class _TarjetaEnvioDemoState extends State<TarjetaEnvioDemo> {
  /// Carga elegida (índice en [cargasEnvioDemo]); `null` = sin elegir.
  int? _carga;
  String? _aviso;

  String _nombreRol(bool admin) =>
      admin ? SesionDemoNombres.admin : SesionDemoNombres.user;

  @override
  Widget build(BuildContext context) {
    final MqttService s = context.watch<MqttService>();
    final SesionLocal sesion = context.watch<SesionLocal>();
    final bool admin = sesion.rol == RolUsuario.administrador;
    final PedidoDemo? actual = s.pedidoDemo;
    final bool solicitudActiva =
        actual != null && !actual.esEnvio && actual.estado.activo;
    final PedidoDemo? envio = actual != null && actual.esEnvio ? actual : null;

    return CockpitCard(
      key: const Key('envio-demo'),
      borde: envio?.estado == EstadoPedidoDemo.esperandoReceptor
          ? CockpitColors.warning.withValues(alpha: 0.7)
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          const SectionLabel(
            icono: Icons.route_outlined,
            etiqueta: 'Recorrido',
          ),
          const SizedBox(height: 4),
          Text(
            'Envío por Pista C lineal · 0 → 2 → 4 → 6 m (META)',
            key: const Key('recorrido-subtitulo'),
            style: CockpitText.bodySm.copyWith(
              color: CockpitColors.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 12),
          if (solicitudActiva)
            Text(
              'Hay una solicitud de pedido en curso. Los envíos se habilitan '
              'al terminarla.',
              key: const Key('envio-ocupado'),
              style: CockpitText.bodySm.copyWith(
                color: CockpitColors.onSurfaceVariant,
              ),
            )
          else if (envio == null)
            ..._formulario(s, sesion, admin)
          else ...<Widget>[
            ResumenViajeDemo(servicio: s, pedido: envio, prefijo: 'envio'),
            const SizedBox(height: 12),
            ..._acciones(s, sesion, envio, admin),
          ],
          if (_aviso != null) ...<Widget>[
            const SizedBox(height: 8),
            Text(
              _aviso!,
              key: const Key('envio-error'),
              style: CockpitText.bodySm.copyWith(color: CockpitColors.error),
            ),
          ],
        ],
      ),
    );
  }

  List<Widget> _formulario(MqttService s, SesionLocal sesion, bool admin) {
    final int? elegida = _carga;
    return <Widget>[
      Text(
        '¿QUÉ SE ENVÍA?',
        style: CockpitText.telemetrySm.copyWith(
          color: CockpitColors.onSurfaceVariant,
        ),
      ),
      const SizedBox(height: 6),
      Wrap(
        key: const Key('envio-cargas'),
        spacing: 8,
        runSpacing: 4,
        children: <Widget>[
          for (int i = 0; i < cargasEnvioDemo.length; i++)
            ChoiceChip(
              key: Key('envio-carga-$i'),
              avatar: Icon(
                i == 0 ? Icons.block_outlined : Icons.inventory_2_outlined,
                size: 16,
              ),
              label: Text(cargasEnvioDemo[i].nombre),
              selected: elegida == i,
              materialTapTargetSize: MaterialTapTargetSize.padded,
              onSelected: (_) => setState(() {
                _carga = i;
                _aviso = null;
              }),
            ),
        ],
      ),
      const SizedBox(height: 6),
      Text(
        elegida == null
            ? 'Elige una opción para habilitar el envío.'
            : cargasEnvioDemo[elegida].detalle,
        key: const Key('envio-carga-detalle'),
        style: CockpitText.bodySm.copyWith(
          color: elegida == null
              ? CockpitColors.warning
              : CockpitColors.onSurfaceVariant,
        ),
      ),
      const SizedBox(height: 12),
      FilledButton.icon(
        key: const Key('iniciar-recorrido'),
        onPressed: elegida == null || !s.puedeSolicitarPedidoDemo
            ? null
            : () {
                final bool ok = s.solicitarEnvioDemo(
                  carga: cargasEnvioDemo[elegida],
                  emisorAdmin: admin,
                  emisor: sesion.nombre.isEmpty ? null : sesion.nombre,
                );
                setState(
                  () => _aviso = ok ? null : 'Ya hay un viaje en curso.',
                );
              },
        icon: const Icon(Icons.play_arrow_rounded),
        label: const Text('Iniciar recorrido'),
      ),
    ];
  }

  List<Widget> _acciones(
    MqttService s,
    SesionLocal sesion,
    PedidoDemo envio,
    bool admin,
  ) {
    final bool receptor = admin != envio.emisorAdmin;
    switch (envio.estado) {
      case EstadoPedidoDemo.esperandoReceptor:
        if (!receptor) {
          final String otro = _nombreRol(!admin);
          return <Widget>[
            _Aviso(
              clave: const Key('envio-aviso-receptor'),
              texto:
                  'El robot espera en el Cuarto de Componentes. Cambia a '
                  '$otro para confirmar la recepción y arrancar el viaje.',
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              key: const Key('envio-cambiar-rol'),
              onPressed: () => sesion.cambiarCuentaDemo(admin: !admin),
              icon: const Icon(Icons.swap_horiz, size: 18),
              label: Text('Cambiar a $otro'),
            ),
          ];
        }
        return <Widget>[
          _Aviso(
            clave: const Key('envio-receptor'),
            texto:
                'Envío para ti: ${envio.componente}. Confirma para que el '
                'robot salga hacia la META.',
          ),
          const SizedBox(height: 8),
          FilledButton.icon(
            key: const Key('envio-confirmar'),
            onPressed: () =>
                setState(() => _aviso = s.confirmarEnvioDemo(porAdmin: admin)),
            icon: const Icon(Icons.check_circle_outline, size: 18),
            label: const Text('Confirmar envío / Aceptar recepción'),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            key: const Key('envio-cancelar'),
            style: OutlinedButton.styleFrom(
              foregroundColor: CockpitColors.error,
            ),
            onPressed: s.cancelarEnvioDemo,
            icon: const Icon(Icons.block, size: 18),
            label: const Text('Cancelar'),
          ),
        ];
      case EstadoPedidoDemo.enCamino:
        return <Widget>[
          Text(
            'En camino con: ${envio.componente}.',
            key: const Key('envio-carga-en-curso'),
            style: CockpitText.bodySm.copyWith(color: CockpitColors.primary),
          ),
        ];
      case EstadoPedidoDemo.pendienteAprobacion:
        return const <Widget>[];
      case EstadoPedidoDemo.entregado:
      case EstadoPedidoDemo.rechazado:
      case EstadoPedidoDemo.cancelado:
      case EstadoPedidoDemo.canceladoSeguridad:
        return <Widget>[
          FilledButton.icon(
            key: const Key('envio-nuevo'),
            onPressed: () {
              s.descartarPedidoDemo();
              setState(() {
                _carga = null;
                _aviso = null;
              });
            },
            icon: const Icon(Icons.add, size: 18),
            label: const Text('Nuevo envío'),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            key: const Key('envio-reiniciar'),
            onPressed: () {
              s.reiniciarDemo();
              setState(() {
                _carga = null;
                _aviso = null;
              });
            },
            icon: const Icon(Icons.restart_alt, size: 18),
            label: const Text('Reiniciar Demo'),
          ),
        ];
    }
  }
}

class _Aviso extends StatelessWidget {
  const _Aviso({required this.clave, required this.texto});

  final Key clave;
  final String texto;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: clave,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: CockpitColors.warning.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(CockpitRadius.md),
        border: Border.all(
          color: CockpitColors.warning.withValues(alpha: 0.35),
        ),
      ),
      child: Text(
        texto,
        style: CockpitText.bodySm.copyWith(color: CockpitColors.warning),
      ),
    );
  }
}
