import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/alertas/centro_alertas.dart';
import '../../core/demo/pedidos_demo.dart';
import '../../core/demo/simulacion_pista.dart';
import '../../core/models/estado.dart';
import '../../core/models/ultrasonido.dart';
import '../../core/mqtt/mqtt_service.dart';
import '../../core/operacion/capa3_operacional.dart';
import '../../core/theme/cockpit_theme.dart';
import '../auth/catalogo_pistas.dart';
import '../auth/pantalla_escaneo_pista.dart';
import '../auth/sesion_local.dart';
import '../conexion/acceso_operacion.dart';
import '../conexion/tarjeta_conexion.dart';
import '../pedidos/tarjeta_pedido_demo.dart';
import 'cockpit_datos.dart';
import 'cockpit_ui.dart';
import 'conexion_cockpit.dart';
import 'mapa_pista.dart';
import 'radar_hud.dart';
import 'telemetria_screen.dart';

/// **Dashboard**: estado del robot, enlace MQTT, energía 3S, línea (4×
/// TCRT5000), motores, obstáculos y analítica de sesión.
///
/// Todo sale de `MqttService`. Lo que el robot no mide (corriente,
/// temperatura, RPM, celdas) no se inventa: o se calcula y se marca como
/// estimado (RPM, celdas ≈ V/3) o no se muestra.
///
/// Con [tecnico] en `false` es la **vista limpia** por defecto (Operador, o
/// Administrador sin Modo Desarrollador): solo el mapa de la pista activa y la
/// opción de realizar un envío.
class PantallaDashboard extends StatelessWidget {
  const PantallaDashboard({super.key, this.tecnico = true});

  /// Muestra las tarjetas técnicas (estado, enlace, obstáculos, detalle).
  final bool tecnico;

  @override
  Widget build(BuildContext context) {
    final MqttService servicio = context.watch<MqttService>();
    final bool circuitoCerrado = TelemetriaScreen.esCircuitoCerrado(context);
    final PistaLocal? pistaActiva = context.watch<CatalogoPistas?>()?.activa;
    final Estado? e = servicio.ultimoEstado;
    final Ultrasonido? u = servicio.ultimoUltrasonido;
    final bool sin = estadoSinSenal(e);
    final bool demo = sesionEsDemo(context);
    // Operación real: sin conexión establecida no hay nada operativo.
    final bool habilitada = operacionHabilitada(context);
    final SesionLocal? sesion = context.watch<SesionLocal?>();
    final bool conSesion = sesion?.activa ?? false;
    // Demo con sesión: flujo de pedidos simulado Usuario ↔ Admin (sin MQTT).
    final bool pedidosDemo = conSesion && demo;
    final bool avisoAdmin =
        pedidosDemo &&
        sesion!.rol == RolUsuario.administrador &&
        servicio.pedidoDemoPendiente;

    if (!tecnico) {
      return ListView(
        key: const Key('vista-limpia'),
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: <Widget>[
          if (avisoAdmin) ...<Widget>[
            const _AvisoPedidoPendiente(),
            const SizedBox(height: 12),
          ],
          if (conSesion && !demo) ...<Widget>[
            TarjetaConexion(servicio: servicio),
            const SizedBox(height: 12),
          ],
          const TarjetaMapaPista(tecnico: false),
          if (habilitada) ...<Widget>[
            const SizedBox(height: 12),
            if (pedidosDemo) ...<Widget>[
              const TarjetaPedidoDemo(),
              const SizedBox(height: 12),
            ],
            if (circuitoCerrado) ...<Widget>[
              _TarjetaRecorrido(servicio: servicio, pista: pistaActiva),
              const SizedBox(height: 12),
            ],
            _TarjetaOperacionCapa3(
              servicio: servicio,
              tecnico: false,
              pedidosDemo: pedidosDemo,
            ),
          ],
        ],
      );
    }

    return ListView(
      key: const PageStorageKey<String>('dashboard'),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 120),
      children: <Widget>[
        if (avisoAdmin) ...<Widget>[
          const _AvisoPedidoPendiente(),
          const SizedBox(height: 12),
        ],
        if (sin) ...<Widget>[
          _TarjetaEspera(servicio: servicio),
          const SizedBox(height: 12),
        ],
        // Vista principal: Mapa de Pista con misión, destinos y pausa.
        const TarjetaMapaPista(),
        const SizedBox(height: 12),
        if (habilitada) ...<Widget>[
          if (pedidosDemo) ...<Widget>[
            const TarjetaPedidoDemo(),
            const SizedBox(height: 12),
          ],
          // En circuito cerrado (0 torres): recorrido completo; pedidos unificados en Capa 3.
          if (circuitoCerrado) ...<Widget>[
            _TarjetaRecorrido(servicio: servicio, pista: pistaActiva),
            const SizedBox(height: 12),
          ],
          _TarjetaOperacionCapa3(
            servicio: servicio,
            tecnico: true,
            pedidosDemo: pedidosDemo,
          ),
          const SizedBox(height: 12),
        ],
        CockpitColumnas(
          children: <Widget>[
            _TarjetaEstadoRobot(estado: e, sin: sin),
            // En Demo no hay nada relacionado con la conexión.
            if (!demo) _TarjetaEnlace(servicio: servicio),
            _TarjetaObstaculos(ultrasonido: u),
            _DetalleTecnico(estado: e, sin: sin),
          ],
        ),
      ],
    );
  }
}

/// **Detalle técnico**: Energía 3S, sensores de línea (4× TCRT5000) y motores
/// agrupados en un panel plegado por defecto, para que el Dashboard muestre
/// primero lo esencial (mapa, estado, enlace y obstáculos).
///
/// Al estar plegado, `ExpansionTile` no construye las tarjetas hasta que el
/// operador lo abre.
class _DetalleTecnico extends StatelessWidget {
  const _DetalleTecnico({required this.estado, required this.sin});

  final Estado? estado;
  final bool sin;

  @override
  Widget build(BuildContext context) {
    return CockpitCard(
      padding: EdgeInsets.zero,
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          key: const PageStorageKey<String>('dashboard-detalle-tecnico'),
          initiallyExpanded: false,
          tilePadding: const EdgeInsets.symmetric(horizontal: 16),
          childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          shape: const Border(),
          collapsedShape: const Border(),
          iconColor: CockpitColors.primary,
          collapsedIconColor: CockpitColors.onSurfaceVariant,
          leading: Container(
            width: 32,
            height: 32,
            decoration: const BoxDecoration(
              color: CockpitColors.surfaceContainer,
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.tune,
              size: 16,
              color: CockpitColors.primary,
            ),
          ),
          title: Text(
            'Detalle técnico',
            style: CockpitText.labelMd.copyWith(color: CockpitColors.onSurface),
          ),
          subtitle: Text(
            'Energía · Línea · Motores',
            style: CockpitText.telemetrySm.copyWith(
              color: CockpitColors.onSurfaceVariant,
            ),
          ),
          children: <Widget>[
            _TarjetaEnergia(estado: estado, sin: sin),
            const SizedBox(height: 12),
            _TarjetaIr(estado: estado, sin: sin),
            const SizedBox(height: 12),
            _TarjetaMotores(estado: estado, sin: sin),
          ],
        ),
      ),
    );
  }
}

/// Aviso (Admin en Demo) de que hay una solicitud de pedido por atender.
class _AvisoPedidoPendiente extends StatelessWidget {
  const _AvisoPedidoPendiente();

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const Key('pedido-demo-aviso-pendiente'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: CockpitColors.warning.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(CockpitRadius.md),
        border: Border.all(color: CockpitColors.warning.withValues(alpha: 0.5)),
      ),
      child: Row(
        children: <Widget>[
          const Icon(
            Icons.notification_important_outlined,
            size: 20,
            color: CockpitColors.warning,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              '1 solicitud de pedido pendiente de aprobación',
              style: CockpitText.bodySm.copyWith(
                color: CockpitColors.warning,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Tarjeta de recorrido para pistas en **Circuito cerrado** o **Lineal** (`torresControl == 0`):
/// sin entregas ni destinos de laboratorio, solo la acción de completar el recorrido
/// y afinar incrementalmente el perfil calibrado de la pista.
class _TarjetaRecorrido extends StatefulWidget {
  const _TarjetaRecorrido({required this.servicio, required this.pista});

  final MqttService servicio;
  final PistaLocal? pista;

  @override
  State<_TarjetaRecorrido> createState() => _TarjetaRecorridoState();
}

class _TarjetaRecorridoState extends State<_TarjetaRecorrido> {
  bool _viajeRegistrado = false;

  void _iniciar(BuildContext context) {
    _viajeRegistrado = false;
    final double largo = widget.pista?.longitudM ?? largoCanonicoM;
    if (widget.servicio.conectado) {
      enviarOrden(context, widget.servicio, 'auto');
    } else {
      // Respeta la geometría de la pista activa: lineal (Pista C, sin vuelta
      // a 0 m) o circuito cerrado.
      widget.servicio.iniciarRecorridoCircuito(
        longitudM: largo,
        lineal: widget.pista?.esLineal,
        puntosControlM: widget.pista?.metricas?.puntosControlM,
      );
    }
  }

  void _registrarSiCompleto(SimulacionPista? sim) {
    final PistaLocal? pista = widget.pista;
    if (sim == null || !sim.vueltaCompletada || pista == null) {
      if (sim != null && sim.vueltaEnCurso) _viajeRegistrado = false;
      return;
    }
    if (_viajeRegistrado) return;
    _viajeRegistrado = true;
    final CatalogoPistas? catalogo = context.read<CatalogoPistas?>();
    if (catalogo == null) return;
    final double duracion = sim.tiempoS > 0
        ? sim.tiempoS
        : (pista.longitudM / SimulacionPista.velocidadCrucero);
    final double velMedia = pista.longitudM / (duracion > 0 ? duracion : 1);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      catalogo.registrarViajeOperacion(
        pista.id,
        duracionTotalS: duracion,
        velocidadMediaMs: velMedia,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final SimulacionPista? sim = widget.servicio.pista;
    final PistaLocal? pista = widget.pista;
    _registrarSiCompleto(sim);
    final bool enCurso = sim != null && sim.vueltaEnCurso;
    final bool pedidoEnCamino =
        widget.servicio.pedidoDemo?.estado == EstadoPedidoDemo.enCamino;
    final bool completado = sim != null && sim.vueltaCompletada;
    final int pct = sim == null ? 0 : (sim.progresoVuelta * 100).round();

    return CockpitCard(
      key: const Key('tarjeta-recorrido'),
      borde: enCurso
          ? CockpitColors.primary.withValues(alpha: 0.45)
          : (completado ? CockpitColors.ok.withValues(alpha: 0.45) : null),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SectionLabel(
            icono: Icons.route,
            etiqueta: 'Recorrido',
            trailing: enCurso
                ? StatusPill(
                    texto: 'En curso · $pct%',
                    color: CockpitColors.primary,
                  )
                : (completado
                      ? const StatusPill(
                          texto: 'Completado',
                          color: CockpitColors.ok,
                        )
                      : null),
          ),
          const SizedBox(height: 4),
          Text(
            (sim != null || pista?.esLineal == true)
                ? 'Pista lineal · recorrido completo'
                : 'Circuito cerrado · recorrido completo',
            key: const Key('recorrido-subtitulo'),
            style: CockpitText.bodySm.copyWith(
              color: CockpitColors.onSurfaceVariant,
            ),
          ),
          if (enCurso) ...<Widget>[
            const SizedBox(height: 10),
            ProgressTrack(
              fraccion: sim.progresoVuelta,
              color: CockpitColors.primary,
              alto: 6,
            ),
          ] else if (completado) ...<Widget>[
            const SizedBox(height: 8),
            Text(
              'Recorrido completado · meta alcanzada',
              key: const Key('recorrido-estado'),
              style: CockpitText.bodySm.copyWith(color: CockpitColors.ok),
            ),
          ],
          const SizedBox(height: 12),
          FilledButton.icon(
            key: const Key('iniciar-recorrido'),
            // Con un pedido simulado en camino, el viaje del pedido manda.
            onPressed: enCurso || pedidoEnCamino
                ? null
                : () => _iniciar(context),
            icon: Icon(enCurso ? Icons.sync : Icons.play_arrow_rounded),
            label: Text(enCurso ? 'Recorrido en curso' : 'Iniciar recorrido'),
          ),
        ],
      ),
    );
  }
}

/// Estado vacío: todavía no llegó telemetría.
class _TarjetaEspera extends StatelessWidget {
  const _TarjetaEspera({required this.servicio});

  final MqttService servicio;

  @override
  Widget build(BuildContext context) {
    return CockpitCard(
      borde: CockpitColors.primary.withValues(alpha: 0.35),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const Icon(Icons.sensors, color: CockpitColors.primary, size: 28),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  'ESPERANDO TELEMETRÍA DEL ROBOT…',
                  style: CockpitText.labelMd.copyWith(
                    color: CockpitColors.primary,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Enciende el ESP32 o abre el simulador P10 para ver los '
                  'sensores en vivo. El Modo Demo se activa desde la pantalla '
                  'de acceso.',
                  style: CockpitText.bodySm.copyWith(
                    color: CockpitColors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// "Misión activa" del robot: modo, motivo de parada, velocidad y error de línea.
class _TarjetaEstadoRobot extends StatelessWidget {
  const _TarjetaEstadoRobot({required this.estado, required this.sin});

  final Estado? estado;
  final bool sin;

  @override
  Widget build(BuildContext context) {
    final Estado? e = estado;
    final ParadaInfo parada = describirParada(e?.parada ?? 'ninguna');

    final String titulo;
    final String subtitulo;
    final String pildora;
    final Color colorPildora;
    final IconData icono;
    if (sin || e == null) {
      titulo = 'Sin telemetría';
      subtitulo = 'Esperando datos del robot';
      pildora = 'SIN SEÑAL';
      colorPildora = CockpitColors.outline;
      icono = Icons.signal_cellular_off;
    } else {
      titulo = e.esAutonomo ? 'Seguimiento de línea' : 'Control manual';
      subtitulo =
          'Paquete #${e.numero} · ${e.ordenes} órdenes · activo ${e.tiempoEncendido}';
      icono = e.esAutonomo
          ? Icons.navigation_outlined
          : Icons.sports_esports_outlined;
      if (parada.detenido) {
        pildora = parada.corta;
        colorPildora = parada.nivel == NivelAlerta.critica
            ? CockpitColors.hazard
            : CockpitColors.warning;
      } else {
        pildora = e.esAutonomo ? 'AUTÓNOMO' : 'MANUAL';
        colorPildora = e.esAutonomo
            ? CockpitColors.primary
            : CockpitColors.secondary;
      }
    }

    return CockpitCard(
      degradado: const LinearGradient(
        begin: Alignment.centerLeft,
        end: Alignment.bottomRight,
        colors: <Color>[
          CockpitColors.surfaceLow,
          CockpitColors.surfaceLow,
          Color(0xFF12292E),
        ],
        stops: <double>[0, 0.55, 1],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SectionLabel(
            icono: Icons.flag_outlined,
            etiqueta: 'Estado del robot',
            trailing: StatusPill(texto: pildora, color: colorPildora),
          ),
          const SizedBox(height: 14),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(titulo, style: CockpitText.headlineSm),
                    const SizedBox(height: 2),
                    Text(
                      subtitulo,
                      style: CockpitText.bodySm.copyWith(
                        color: CockpitColors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(icono, color: CockpitColors.primary, size: 26),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: <Widget>[
              Expanded(
                child: CockpitCell(
                  etiqueta: 'Vel. media',
                  valor: sin || e == null
                      ? '—'
                      : e.velocidadMedia.abs().toStringAsFixed(2),
                  unidad: 'm/s',
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: CockpitCell(
                  etiqueta: 'Error de línea',
                  valor: sin || e == null ? '—' : signo(e.lineaMm),
                  unidad: 'mm',
                  color: sin || e == null
                      ? CockpitColors.onSurface
                      : (e.veLaLinea ? CockpitColors.ok : CockpitColors.error),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Enlace MQTT: broker, QoS, latencia del último ACK y controles de conexión.
class _TarjetaEnlace extends StatelessWidget {
  const _TarjetaEnlace({required this.servicio});

  final MqttService servicio;

  @override
  Widget build(BuildContext context) {
    final enlace = estadoEnlace(servicio);
    final Duration? latencia = servicio.ultimoAck?.latencia;
    final int segundos = servicio.segundosSinDatos;
    final bool hayError = servicio.ultimoError != null && !servicio.simulando;

    return CockpitCard(
      borde: hayError ? CockpitColors.hazard.withValues(alpha: 0.6) : null,
      resplandor: enlace.color == CockpitColors.ok
          ? CockpitColors.primary
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(
                servicio.simulando
                    ? Icons.science_outlined
                    : Icons.hub_outlined,
                color: CockpitColors.primary,
                size: 22,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  servicio.simulando
                      ? 'Simulación local'
                      : '${servicio.host}:${servicio.puertoEfectivo}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: CockpitText.telemetryMd.copyWith(
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              StatusPill(texto: enlace.texto, color: enlace.color),
            ],
          ),
          const SizedBox(height: 12),
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                const Expanded(
                  child: CockpitCell(
                    etiqueta: 'QoS órd.',
                    valor: 'QoS 1',
                    tamano: 16,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: CockpitCell(
                    etiqueta: 'Lat. ACK',
                    valor: latencia == null
                        ? '—'
                        : '${latencia.inMilliseconds}',
                    unidad: latencia == null ? null : 'ms',
                    tamano: 16,
                    color: CockpitColors.primary,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: CockpitCell(
                    etiqueta: 'Último RX',
                    valor: segundos < 0 ? '—' : '$segundos',
                    unidad: segundos < 0 ? null : 's',
                    tamano: 16,
                    color: servicio.recibiendoDatos
                        ? CockpitColors.ok
                        : CockpitColors.warning,
                  ),
                ),
              ],
            ),
          ),
          if (hayError) ...<Widget>[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: CockpitColors.hazard.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(CockpitRadius.md),
                border: Border.all(
                  color: CockpitColors.hazard.withValues(alpha: 0.4),
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  const Icon(
                    Icons.warning_amber_rounded,
                    color: CockpitColors.error,
                    size: 18,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      servicio.ultimoError!,
                      style: CockpitText.bodySm.copyWith(
                        color: CockpitColors.error,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 12),
          ConexionControles(servicio: servicio),
        ],
      ),
    );
  }
}

/// Batería Li-Ion 3S: % y tensión del pack, umbrales del firmware y celdas
/// estimadas (el robot mide solo el pack, no cada celda).
class _TarjetaEnergia extends StatelessWidget {
  const _TarjetaEnergia({required this.estado, required this.sin});

  final Estado? estado;
  final bool sin;

  @override
  Widget build(BuildContext context) {
    final Estado? e = sin ? null : estado;
    final NivelBateria nivel = nivelBateria(e);

    final Color color;
    final String estadoTexto;
    switch (nivel) {
      case NivelBateria.corte:
        color = CockpitColors.hazard;
        estadoTexto = 'CORTE ≤ 9.90 V';
      case NivelBateria.aviso:
        color = CockpitColors.warning;
        estadoTexto = 'AVISO ≤ 10.30 V';
      case NivelBateria.nominal:
        color = e != null && e.bateria <= 40
            ? CockpitColors.warning
            : CockpitColors.ok;
        estadoTexto = 'NOMINAL';
      case NivelBateria.sinMedida:
        color = CockpitColors.outline;
        estadoTexto = 'SIN MEDIDA';
    }
    final double vPack = e?.bateriaV ?? 0;
    final double vCelda = celdaEstimadaV(vPack);

    return CockpitCard(
      resplandor: nivel == NivelBateria.corte ? CockpitColors.hazard : null,
      borde: nivel == NivelBateria.corte
          ? CockpitColors.hazard.withValues(alpha: 0.6)
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: CockpitColors.surfaceContainer,
                  borderRadius: BorderRadius.circular(CockpitRadius.md),
                ),
                child: Icon(
                  nivel == NivelBateria.corte || nivel == NivelBateria.aviso
                      ? Icons.battery_alert
                      : Icons.bolt,
                  color: CockpitColors.primary,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    const Text(
                      'Matriz de energía 3S',
                      style: CockpitText.titleMd,
                    ),
                    Text(
                      'Li-Ion · 11.1 V nom. / 12.60 V máx.',
                      style: CockpitText.telemetrySm.copyWith(
                        color: CockpitColors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: <Widget>[
                  Text(
                    e == null ? '—' : '${e.bateria}%',
                    style: cifra(size: 28, color: color),
                  ),
                  Text(
                    estadoTexto,
                    style: CockpitText.telemetrySm.copyWith(color: color),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 12),
          ProgressTrack(
            fraccion: e == null ? 0 : e.bateria / 100,
            color: nivel == NivelBateria.nominal
                ? CockpitColors.primary
                : color,
            alto: 10,
          ),
          const SizedBox(height: 6),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: <Widget>[
              Text(
                'Pack: ${e == null ? '—' : e.bateriaV.toStringAsFixed(2)} V',
                style: CockpitText.telemetrySm.copyWith(
                  color: CockpitColors.onSurface,
                ),
              ),
              Text(
                'Corte seguro: 9.90 V',
                style: CockpitText.telemetrySm.copyWith(
                  color: CockpitColors.onSurfaceVariant,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: <Widget>[
              for (int i = 1; i <= 3; i++) ...<Widget>[
                if (i > 1) const SizedBox(width: 8),
                Expanded(
                  child: CockpitCell(
                    etiqueta: 'Celda $i ≈',
                    valor: e == null ? '—' : vCelda.toStringAsFixed(2),
                    unidad: e == null ? null : 'V',
                    tamano: 16,
                    extra: ProgressTrack(
                      fraccion: e == null ? 0 : fraccionCelda(vCelda),
                      color: color == CockpitColors.outline
                          ? CockpitColors.outline
                          : CockpitColors.ok,
                      alto: 4,
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 8),
          Text(
            'Celdas estimadas (V del pack ÷ 3): el robot mide solo el pack.',
            style: CockpitText.telemetrySm.copyWith(
              color: CockpitColors.onSurfaceVariant,
              fontSize: 10,
            ),
          ),
        ],
      ),
    );
  }
}

/// Matriz IR: 4 TCRT5000 y posición de la línea.
class _TarjetaIr extends StatelessWidget {
  const _TarjetaIr({required this.estado, required this.sin});

  final Estado? estado;
  final bool sin;

  @override
  Widget build(BuildContext context) {
    final Estado? e = sin ? null : estado;
    final List<bool> activos = e == null
        ? List<bool>.filled(4, false)
        : canalesIr(e.lineaMm);

    final String estadoTexto;
    final Color colorEstado;
    if (e == null) {
      estadoTexto = 'SIN SEÑAL';
      colorEstado = CockpitColors.outline;
    } else if (!e.veLaLinea) {
      estadoTexto = 'LÍNEA PERDIDA';
      colorEstado = CockpitColors.error;
    } else if (e.lineaMm.abs() <= 4.5) {
      estadoTexto = 'ALINEADO · CENTRADO';
      colorEstado = CockpitColors.ok;
    } else {
      estadoTexto = e.lineaMm > 0 ? 'DESVIADO A LA IZQ.' : 'DESVIADO A LA DER.';
      colorEstado = CockpitColors.warning;
    }

    return CockpitCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SectionLabel(
            icono: Icons.alt_route,
            etiqueta: 'Matriz IR · 4× TCRT5000',
            trailing: StatusPill(
              texto: e == null ? 'OFFSET —' : 'OFFSET ${signo(e.lineaMm)} mm',
              color: CockpitColors.primary,
              punto: false,
            ),
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: CockpitColors.surfaceLowest,
              borderRadius: BorderRadius.circular(CockpitRadius.md),
            ),
            child: Column(
              children: <Widget>[
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: <Widget>[
                    Text(
                      'CH 1 (IZQ)',
                      style: CockpitText.telemetrySm.copyWith(
                        color: CockpitColors.onSurfaceVariant,
                      ),
                    ),
                    Flexible(
                      child: Text(
                        estadoTexto,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: CockpitText.labelMd.copyWith(
                          fontSize: 11,
                          color: colorEstado,
                        ),
                      ),
                    ),
                    Text(
                      'CH 4 (DER)',
                      style: CockpitText.telemetrySm.copyWith(
                        color: CockpitColors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: <Widget>[
                    for (int i = 0; i < 4; i++) ...<Widget>[
                      if (i > 0) const SizedBox(width: 8),
                      Expanded(
                        child: _CanalIr(numero: i + 1, activo: activos[i]),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 10),
                _PistaLinea(lineaMm: e?.lineaMm),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _CanalIr extends StatelessWidget {
  const _CanalIr({required this.numero, required this.activo});

  final int numero;
  final bool activo;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label:
          'Sensor $numero: ${activo ? 'sobre la línea' : 'fuera de la línea'}',
      excludeSemantics: true,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        height: 56,
        decoration: BoxDecoration(
          color: activo
              ? CockpitColors.primaryTonal
              : CockpitColors.surfaceContainer,
          borderRadius: BorderRadius.circular(CockpitRadius.md),
          border: Border.all(
            color: activo
                ? CockpitColors.primary.withValues(alpha: 0.7)
                : Colors.transparent,
          ),
          boxShadow: activo
              ? <BoxShadow>[
                  BoxShadow(
                    color: CockpitColors.primary.withValues(alpha: 0.25),
                    blurRadius: 8,
                  ),
                ]
              : null,
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            Text(
              '$numero',
              style: mono(
                size: 12,
                color: activo
                    ? CockpitColors.primary
                    : CockpitColors.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 6),
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: activo
                    ? CockpitColors.primary
                    : CockpitColors.outlineVariant,
                boxShadow: activo
                    ? <BoxShadow>[
                        BoxShadow(
                          color: CockpitColors.primary.withValues(alpha: 0.8),
                          blurRadius: 6,
                        ),
                      ]
                    : null,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Pista con marcador: dónde ve la línea la regleta (±32 mm).
class _PistaLinea extends StatelessWidget {
  const _PistaLinea({required this.lineaMm});

  final double? lineaMm;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints c) {
        const double alto = 14;
        const double marcador = 44;
        final double ancho = c.maxWidth;
        final double? l = lineaMm;
        final double fraccion = l == null ? 0.5 : fraccionPistaLinea(l);
        final double izq = (ancho - marcador) * fraccion;
        return SizedBox(
          height: alto,
          child: Stack(
            alignment: Alignment.centerLeft,
            children: <Widget>[
              Container(
                height: 6,
                decoration: BoxDecoration(
                  color: CockpitColors.surfaceContainer,
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
              Positioned(
                left: ancho / 2 - 1,
                child: Container(
                  width: 2,
                  height: alto,
                  color: CockpitColors.outline,
                ),
              ),
              if (l != null)
                AnimatedPositioned(
                  duration: const Duration(milliseconds: 250),
                  curve: Curves.easeOutCubic,
                  left: izq,
                  child: Container(
                    width: marcador,
                    height: 8,
                    decoration: BoxDecoration(
                      color: CockpitColors.primary,
                      borderRadius: BorderRadius.circular(4),
                      boxShadow: <BoxShadow>[
                        BoxShadow(
                          color: CockpitColors.primary.withValues(alpha: 0.6),
                          blurRadius: 8,
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

/// Los dos motores (izquierdo y derecho) con velocidad y RPM estimadas.
class _TarjetaMotores extends StatelessWidget {
  const _TarjetaMotores({required this.estado, required this.sin});

  final Estado? estado;
  final bool sin;

  @override
  Widget build(BuildContext context) {
    final Estado? e = sin ? null : estado;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Expanded(
          child: _Motor(etiqueta: 'M-IZQ', v: e?.vIzq),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: _Motor(etiqueta: 'M-DER', v: e?.vDer),
        ),
      ],
    );
  }
}

class _Motor extends StatelessWidget {
  const _Motor({required this.etiqueta, required this.v});

  final String etiqueta;
  final double? v;

  @override
  Widget build(BuildContext context) {
    final double? vel = v;
    final bool parado = vel == null || vel.abs() < 0.005;
    final bool atras = vel != null && vel < -0.005;
    final Color color = vel == null
        ? CockpitColors.outline
        : (atras ? CockpitColors.warning : CockpitColors.primary);
    final String sentido = vel == null
        ? '—'
        : (parado ? 'ALTO' : (atras ? 'ATRÁS' : 'ADEL.'));

    return CockpitCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  etiqueta,
                  style: CockpitText.labelMd.copyWith(
                    color: CockpitColors.onSurfaceVariant,
                  ),
                ),
              ),
              Icon(
                parado
                    ? Icons.pause_circle_outline
                    : (atras ? Icons.rotate_left : Icons.rotate_right),
                color: color,
                size: 20,
              ),
            ],
          ),
          const SizedBox(height: 6),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: <Widget>[
                Text(
                  vel == null ? '—' : signo(vel, decimales: 2),
                  style: cifra(size: 24),
                ),
                const SizedBox(width: 3),
                Text(
                  'm/s',
                  style: mono(
                    size: 11,
                    peso: FontWeight.w500,
                    color: CockpitColors.onSurfaceVariant,
                    espaciado: 0,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          ProgressTrack(
            fraccion: vel == null ? 0 : math.min(1.0, vel.abs() / 0.6),
            color: color,
          ),
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: <Widget>[
              _DatoPeque(
                etiqueta: 'RPM ≈',
                valor: vel == null
                    ? '—'
                    : rpmDeVelocidad(vel).abs().toStringAsFixed(0),
              ),
              _DatoPeque(
                etiqueta: 'SENTIDO',
                valor: sentido,
                color: color,
                derecha: true,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _DatoPeque extends StatelessWidget {
  const _DatoPeque({
    required this.etiqueta,
    required this.valor,
    this.color = CockpitColors.onSurface,
    this.derecha = false,
  });

  final String etiqueta;
  final String valor;
  final Color color;
  final bool derecha;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: derecha
          ? CrossAxisAlignment.end
          : CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          etiqueta,
          style: CockpitText.telemetrySm.copyWith(
            color: CockpitColors.onSurfaceVariant,
            fontSize: 10,
          ),
        ),
        Text(valor, style: cifra(size: 14, color: color)),
      ],
    );
  }
}

/// HUD de obstáculos: lo que ve cada HC-SR04P (no hay cámara en el robot).
class _TarjetaObstaculos extends StatelessWidget {
  const _TarjetaObstaculos({required this.ultrasonido});

  final Ultrasonido? ultrasonido;

  @override
  Widget build(BuildContext context) {
    final Ultrasonido? u = ultrasonido;
    final ZonaSonar zf = zonaFrente(u);
    final ZonaSonar za = zonaAtras(u);
    final bool fallo = zf == ZonaSonar.fallo || za == ZonaSonar.fallo;
    final bool vigente = zf != ZonaSonar.sinSenal && zf != ZonaSonar.sinDatos;

    return CockpitCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SectionLabel(
            icono: Icons.sensors,
            etiqueta: 'HUD de obstáculos',
            trailing: StatusPill(
              texto: fallo ? 'FALLO' : (vigente ? '2 CANALES' : 'SIN SEÑAL'),
              color: fallo
                  ? CockpitColors.hazard
                  : (vigente ? CockpitColors.ok : CockpitColors.outline),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Expanded(
                child: TileSonar(
                  etiqueta: 'Frente',
                  icono: Icons.arrow_upward,
                  cm: u?.frenteCm,
                  zona: zf,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: TileSonar(
                  etiqueta: 'Atrás',
                  icono: Icons.arrow_downward,
                  cm: u?.atrasCm,
                  zona: za,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Tarjeta operacional de **Capa 3** (Rutas + Pedidos + Seguridad MPU-6050).
///
/// En vista de Operador (`tecnico == false`) se mantiene libre de jerga técnica
/// (`EN VIVO` / `DEMO`, sin exponer términos de transporte ni brokers).
class _TarjetaOperacionCapa3 extends StatelessWidget {
  const _TarjetaOperacionCapa3({
    required this.servicio,
    required this.tecnico,
    this.pedidosDemo = false,
  });

  final MqttService servicio;
  final bool tecnico;

  /// En la Demo con sesión los pedidos van por `TarjetaPedidoDemo`
  /// (Usuario ↔ Admin): aquí se ocultan sus botones para no duplicar el flujo.
  final bool pedidosDemo;

  @override
  Widget build(BuildContext context) {
    final Capa3OperacionalController c = servicio.capa3;
    final bool enAlertaMpu =
        c.alertaMpu != null ||
        c.estadoRuta == EstadoRutaOperacional.errorSeguridad ||
        c.estadoRuta == EstadoRutaOperacional.recuperacionManual;
    final bool esCerradaSinParada =
        c.tipoRuta == TipoRutaOperacional.cerrada && !c.paradaConfigurada;
    final bool puedeCancelar =
        c.estadoPedido == EstadoPedidoOperacional.solicitado ||
        c.estadoPedido == EstadoPedidoOperacional.enTransito;

    return CockpitCard(
      key: const Key('tarjeta-capa3'),
      borde: enAlertaMpu
          ? CockpitColors.hazard.withValues(alpha: 0.75)
          : CockpitColors.outlineVariant.withValues(alpha: 0.45),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SectionLabel(
            icono: Icons.alt_route,
            etiqueta: 'Operación de ruta y pedidos',
            trailing: StatusPill(
              texto: servicio.simulando ? 'DEMO' : 'EN VIVO',
              color: servicio.simulando
                  ? CockpitColors.secondary
                  : CockpitColors.ok,
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: <Widget>[
              StatusPill(
                texto: 'Ruta: ${c.estadoRuta.clave}',
                color: enAlertaMpu
                    ? CockpitColors.hazard
                    : CockpitColors.primary,
              ),
              StatusPill(
                texto: 'Pedido: ${c.estadoPedido.clave}',
                color:
                    c.estadoPedido == EstadoPedidoOperacional.cancelacionSegura
                    ? CockpitColors.warning
                    : (c.estadoPedido == EstadoPedidoOperacional.enTransito
                          ? CockpitColors.ok
                          : CockpitColors.onSurfaceVariant),
              ),
              if (c.paradaConfigurada)
                StatusPill(
                  texto: 'Parada: ${c.paradaNombre}',
                  color: CockpitColors.ok,
                ),
            ],
          ),
          if (enAlertaMpu) ...<Widget>[
            const SizedBox(height: 12),
            Container(
              key: const Key('capa3-banner-mpu'),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: CockpitColors.hazard.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(CockpitRadius.md),
                border: Border.all(
                  color: CockpitColors.hazard.withValues(alpha: 0.65),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      const Icon(
                        Icons.gpp_bad_outlined,
                        color: CockpitColors.hazard,
                        size: 20,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Alerta de estabilidad: ${c.alertaMpu?.etiqueta ?? "Seguridad activa"}',
                          style: CockpitText.labelMd.copyWith(
                            color: CockpitColors.hazard,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    c.estadoRuta == EstadoRutaOperacional.recuperacionManual
                        ? 'Recuperación manual en curso. Verifica el robot y confirma para reanudar.'
                        : 'Movimiento bloqueado por seguridad. Inicia recuperación manual para continuar.',
                    style: CockpitText.bodySm.copyWith(
                      color: CockpitColors.onSurface,
                    ),
                  ),
                  const SizedBox(height: 10),
                  if (c.estadoRuta == EstadoRutaOperacional.errorSeguridad)
                    FilledButton.icon(
                      key: const Key('capa3-iniciar-recuperacion'),
                      style: FilledButton.styleFrom(
                        backgroundColor: CockpitColors.hazard,
                        foregroundColor: CockpitColors.onSurface,
                      ),
                      onPressed: servicio.iniciarRecuperacionManualCapa3,
                      icon: const Icon(Icons.build_circle_outlined),
                      label: const Text('Iniciar recuperación manual'),
                    )
                  else if (c.estadoRuta ==
                      EstadoRutaOperacional.recuperacionManual)
                    FilledButton.icon(
                      key: const Key('capa3-completar-recuperacion'),
                      style: FilledButton.styleFrom(
                        backgroundColor: CockpitColors.ok,
                        foregroundColor: CockpitColors.primaryText,
                      ),
                      onPressed: servicio.completarRecuperacionManualCapa3,
                      icon: const Icon(Icons.verified_user_outlined),
                      label: const Text('Confirmar recuperación y reanudar'),
                    ),
                ],
              ),
            ),
          ],
          if (esCerradaSinParada) ...<Widget>[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: CockpitColors.surfaceLowest,
                borderRadius: BorderRadius.circular(CockpitRadius.md),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: <Widget>[
                      Text(
                        'Usos en ruta cerrada: ${c.usosCompletados}/${Capa3OperacionalController.usosParaParada}',
                        key: const Key('capa3-usos-contador'),
                        style: CockpitText.telemetrySm.copyWith(
                          color: c.puedeReescanearParada
                              ? CockpitColors.ok
                              : CockpitColors.onSurface,
                        ),
                      ),
                      if (servicio.simulando)
                        OutlinedButton(
                          key: const Key('capa3-registrar-uso'),
                          onPressed: () =>
                              servicio.registrarUsoCapa3(exitoso: true),
                          child: const Text('+1 uso completado'),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  FilledButton.icon(
                    key: const Key('capa3-reescanear-parada'),
                    onPressed: c.puedeReescanearParada
                        ? () {
                            servicio.iniciarReescaneoParadaCapa3('Parada 1');
                            servicio.completarReescaneoParadaCapa3();
                          }
                        : null,
                    icon: const Icon(Icons.add_location_alt_outlined),
                    label: const Text('Reescanear para configurar parada'),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 12),
          _IndicadorEstabilidad(lectura: c.ultimaLecturaInercial),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              OutlinedButton.icon(
                key: const Key('capa3-abrir-escaneo'),
                onPressed: () {
                  final CatalogoPistas? catalogo = context
                      .read<CatalogoPistas?>();
                  if (catalogo == null) return;
                  final PistaLocal? activa = catalogo.activa;
                  final String pistaId =
                      activa?.id ??
                      (catalogo.pistas.isNotEmpty
                          ? catalogo.pistas.first.id
                          : '');
                  if (pistaId.isEmpty) return;
                  Navigator.of(context).push<bool>(
                    MaterialPageRoute<bool>(
                      builder: (_) => PantallaEscaneoPista(
                        catalogo: catalogo,
                        pistaId: pistaId,
                      ),
                    ),
                  );
                },
                icon: const Icon(Icons.radar),
                label: const Text('Escaneo de ruta'),
              ),
              if (!pedidosDemo) ...<Widget>[
                FilledButton.icon(
                  key: const Key('capa3-solicitar-pedido'),
                  onPressed: c.puedeSolicitarPedido
                      ? () => servicio.solicitarPedidoCapa3(
                          paradaId: c.paradaNombre,
                        )
                      : null,
                  icon: const Icon(Icons.local_shipping_outlined),
                  label: const Text('Solicitar pedido'),
                ),
                OutlinedButton.icon(
                  key: const Key('capa3-cancelar-pedido'),
                  onPressed: puedeCancelar
                      ? () => servicio.cancelarPedidoSeguroCapa3()
                      : null,
                  icon: const Icon(Icons.cancel_outlined),
                  label: const Text('Cancelar pedido'),
                ),
                if (c.estadoPedido == EstadoPedidoOperacional.enTransito)
                  OutlinedButton.icon(
                    key: const Key('capa3-entregar-pedido'),
                    onPressed: () {
                      servicio.completarEntregaCapa3();
                      servicio.cerrarEntregaCapa3();
                    },
                    icon: const Icon(Icons.task_alt),
                    label: const Text('Marcar entregado'),
                  ),
                if (c.estadoPedido == EstadoPedidoOperacional.cancelacionSegura)
                  FilledButton.icon(
                    key: const Key('capa3-confirmar-cancelacion'),
                    style: FilledButton.styleFrom(
                      backgroundColor: CockpitColors.warning,
                      foregroundColor: CockpitColors.primaryText,
                    ),
                    onPressed: servicio.confirmarDetencionCancelacionCapa3,
                    icon: const Icon(Icons.check_circle_outline),
                    label: const Text('Confirmar detención segura'),
                  ),
              ],
            ],
          ),
          if (servicio.simulando && !enAlertaMpu) ...<Widget>[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                Text(
                  'Pruebas de seguridad:',
                  style: CockpitText.bodySm.copyWith(
                    color: CockpitColors.onSurfaceVariant,
                  ),
                ),
                ActionChip(
                  key: const Key('capa3-demo-impacto'),
                  label: const Text('Impacto'),
                  onPressed: () =>
                      servicio.dispararAlertaMpuDemo(AlertaMpu6050.impacto),
                ),
                ActionChip(
                  key: const Key('capa3-demo-inclinacion'),
                  label: const Text('Inclinación'),
                  onPressed: () =>
                      servicio.dispararAlertaMpuDemo(AlertaMpu6050.inclinacion),
                ),
                ActionChip(
                  key: const Key('capa3-demo-atascamiento'),
                  label: const Text('Atascamiento'),
                  onPressed: () => servicio.dispararAlertaMpuDemo(
                    AlertaMpu6050.atascamiento,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// Indicador compacto de **Estabilidad del robot** (`pitch`, `roll` y `g`)
/// alimentado desde `sensores/inercial`, sin exponer jerga técnica al Operador.
class _IndicadorEstabilidad extends StatelessWidget {
  const _IndicadorEstabilidad({required this.lectura});

  final LecturaInercial? lectura;

  @override
  Widget build(BuildContext context) {
    final LecturaInercial? l = lectura;
    final bool alerta = l?.alerta != null;
    return Container(
      key: const Key('capa3-estabilidad'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: CockpitColors.surfaceLowest,
        borderRadius: BorderRadius.circular(CockpitRadius.md),
        border: Border.all(
          color: alerta
              ? CockpitColors.hazard.withValues(alpha: 0.65)
              : CockpitColors.outlineVariant.withValues(alpha: 0.4),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(
                Icons.balance_outlined,
                size: 16,
                color: alerta ? CockpitColors.hazard : CockpitColors.primary,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Estabilidad del robot',
                  style: CockpitText.labelMd.copyWith(
                    color: CockpitColors.onSurface,
                  ),
                ),
              ),
              Text(
                l == null
                    ? 'Sin lectura'
                    : (alerta ? l.alerta!.etiqueta : 'Estable'),
                style: CockpitText.telemetrySm.copyWith(
                  color: alerta
                      ? CockpitColors.hazard
                      : (l == null ? CockpitColors.outline : CockpitColors.ok),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 12,
            runSpacing: 4,
            children: <Widget>[
              Text(
                'Pitch: ${l == null ? '—' : '${l.pitch.toStringAsFixed(1)}°'}',
                key: const Key('capa3-estabilidad-pitch'),
                style: CockpitText.telemetrySm.copyWith(
                  color: CockpitColors.onSurfaceVariant,
                ),
              ),
              Text(
                'Roll: ${l == null ? '—' : '${l.roll.toStringAsFixed(1)}°'}',
                key: const Key('capa3-estabilidad-roll'),
                style: CockpitText.telemetrySm.copyWith(
                  color: CockpitColors.onSurfaceVariant,
                ),
              ),
              Text(
                'Acel.: ${l == null ? '—' : '${l.acelG.toStringAsFixed(2)} g'}',
                key: const Key('capa3-estabilidad-acel'),
                style: CockpitText.telemetrySm.copyWith(
                  color: CockpitColors.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
