import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/models/estado.dart';
import '../../core/mqtt/mqtt_service.dart';
import '../../core/theme/cockpit_theme.dart';
import '../auth/catalogo_pistas.dart';
import '../auth/sesion_local.dart';
import '../perfil/pantalla_perfil.dart';
import '../conexion/acceso_operacion.dart';
import '../datos/pantalla_datos.dart';
import 'alertas_p11.dart';
import 'cockpit_datos.dart';
import 'cockpit_ui.dart';
import 'conexion_cockpit.dart';
import 'pantalla_alertas.dart';
import 'pantalla_controles.dart';
import 'pantalla_dashboard.dart';
import 'pantalla_radar.dart';
import 'solicitud_activa.dart';

/// Pantalla principal de la app (P09) con el sistema de diseño
/// **Autonomous Laboratory Cockpit**: barra de app con estado y batería,
/// 5 secciones técnicas en Modo Desarrollador (Dashboard, Controles, Radar,
/// Alertas y Datos) y un botón Freno Remoto siempre a mano.
///
/// Es solo la capa visual: toda la lógica (MQTT, Modo Demo, órdenes, alertas
/// P11 y analítica P12) sigue en `MqttService` y en `core/`.
class TelemetriaScreen extends StatefulWidget {
  const TelemetriaScreen({super.key});

  /// Ancho máximo del contenido en pantallas grandes.
  static const double anchoMaximo = 960;

  /// `true` si se muestran las herramientas técnicas (controles del robot,
  /// radar, alertas, consolas de sensores e historial de datos): solo con una
  /// sesión de Admin en **Modo Desarrollador**. Por defecto la app muestra la
  /// vista limpia (mapa + realizar envío). Sin `SesionLocal` en el árbol
  /// (pruebas de componentes aisladas) se muestra la vista completa.
  static bool vistaTecnica(BuildContext context) {
    try {
      return Provider.of<SesionLocal>(context).modoDesarrollador;
    } on ProviderNotFoundException {
      return true;
    }
  }

  /// `true` cuando la pista activa es de circuito cerrado (`torresControl == 0`,
  /// solo recorrido completo, sin entregas ni destinos de laboratorio).
  /// Sin `CatalogoPistas` en el árbol (pruebas de componentes aisladas) devuelve
  /// `false` para no alterar las pruebas unitarias del flujo de pedidos.
  static bool esCircuitoCerrado(BuildContext context) {
    try {
      final CatalogoPistas catalogo = Provider.of<CatalogoPistas>(context);
      return catalogo.activa?.esCircuitoCerrado ?? true;
    } on ProviderNotFoundException {
      return false;
    }
  }

  @override
  State<TelemetriaScreen> createState() => _TelemetriaScreenState();
}

class _Seccion {
  const _Seccion(this.nombre, this.icono, this.iconoActivo);

  final String nombre;
  final IconData icono;
  final IconData iconoActivo;
}

const List<_Seccion> _secciones = <_Seccion>[
  _Seccion('DASHBOARD', Icons.speed_outlined, Icons.speed),
  _Seccion('CONTROLES', Icons.gamepad_outlined, Icons.gamepad),
  _Seccion('RADAR', Icons.radar_outlined, Icons.radar),
  _Seccion('ALERTAS', Icons.notifications_outlined, Icons.notifications),
  // Modo Desarrollador: consolas de sensores e historial de datos.
  _Seccion('DATOS', Icons.sensors_outlined, Icons.sensors),
];

class _TelemetriaScreenState extends State<TelemetriaScreen> {
  /// Secciones con botones críticos en pantalla (Dashboard: misión y destinos;
  /// Controles: matriz táctil): reservan la franja del Freno Remoto.
  static const Set<int> _seccionesConFranjaFreno = <int>{0, 1};

  /// Alto reservado bajo el contenido de Controles: Freno Remoto (56) + su margen
  /// con la barra de navegación (16) + 8 de respiro.
  static const double alturaFranjaFreno = 80;

  int _indice = 0;
  Timer? _reloj;
  final SolicitudActiva _solicitud = SolicitudActiva();

  @override
  void initState() {
    super.initState();
    // Reevalúa la frescura de los datos ("hace X s", sensores sin señal).
    _reloj = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _reloj?.cancel();
    _solicitud.dispose();
    super.dispose();
  }

  Widget _cuerpo() {
    switch (_indice) {
      case 0:
        return const PantallaDashboard(key: ValueKey<int>(0));
      case 1:
        return const PantallaControles(key: ValueKey<int>(1));
      case 2:
        return const PantallaRadar(key: ValueKey<int>(2));
      case 3:
        return const PantallaAlertas(key: ValueKey<int>(3));
      default:
        return const PantallaDatos(key: ValueKey<int>(4));
    }
  }

  void _abrirConexion() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext contextoHoja) {
        final MqttService s = contextoHoja.watch<MqttService>();
        final enlace = estadoEnlace(s);
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                SectionLabel(
                  icono: Icons.hub_outlined,
                  etiqueta: 'Conexión MQTT',
                  trailing: StatusPill(
                    texto: enlace.texto,
                    color: enlace.color,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  s.simulando
                      ? 'Simulación local: sin red ni broker.'
                      : '${s.host}:${s.puertoEfectivo} · ${s.topicoEstado}',
                  style: CockpitText.telemetrySm.copyWith(
                    color: CockpitColors.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 14),
                ConexionControles(servicio: s),
              ],
            ),
          ),
        );
      },
    );
  }

  /// Rol de la sesión activa (para el botón de la esquina superior); `null`
  /// sin `SesionLocal` en el árbol.
  RolUsuario? _rolActivo(BuildContext context) {
    try {
      return Provider.of<SesionLocal>(context).rol;
    } on ProviderNotFoundException {
      return null;
    }
  }

  /// Abre el Perfil (Operador o Administrador, según la sesión local).
  void _abrirPerfil() {
    Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => const PantallaPerfil()));
  }

  @override
  Widget build(BuildContext context) {
    final MqttService servicio = context.watch<MqttService>();
    final int pendientes = servicio.centroAlertas.pendientes;
    final bool tecnico = TelemetriaScreen.vistaTecnica(context);
    final bool circuitoCerrado = TelemetriaScreen.esCircuitoCerrado(context);
    // En Demo no hay nada de "Conexión": ni botón, ni hoja, ni broker.
    final bool demo = sesionEsDemo(context);
    // Al apagar el Modo Desarrollador se vuelve a la vista principal.
    if (!tecnico) _indice = 0;

    return ChangeNotifierProvider<SolicitudActiva>.value(
      value: _solicitud,
      child: Scaffold(
        appBar: CockpitAppBar(
          servicio: servicio,
          seccion: tecnico
              ? _secciones[_indice].nombre
              : (circuitoCerrado ? 'MAPA Y RECORRIDO' : 'MAPA Y ENVÍOS'),
          // Operación real: la Conexión está siempre a mano al iniciar sesión
          // (no requiere Modo Desarrollador). En Demo no existe.
          alAjustes: demo ? null : _abrirConexion,
          alPerfil: _abrirPerfil,
          rol: _rolActivo(context),
          tecnico: tecnico,
        ),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: TelemetriaScreen.anchoMaximo,
            ),
            child: Column(
              children: <Widget>[
                if (servicio.simulando) const _FranjaDemo(),
                if (!tecnico)
                  const Expanded(child: PantallaDashboard(tecnico: false))
                else ...<Widget>[
                  const Padding(
                    padding: EdgeInsets.fromLTRB(16, 12, 16, 0),
                    child: BannerAlertaActiva(),
                  ),
                  Expanded(
                    child: AnimatedSwitcher(
                      duration: MediaQuery.of(context).disableAnimations
                          ? Duration.zero
                          : const Duration(milliseconds: 220),
                      switchInCurve: Curves.easeOutCubic,
                      transitionBuilder: (
                        Widget hijo,
                        Animation<double> anim,
                      ) => FadeTransition(opacity: anim, child: hijo),
                      child: _cuerpo(),
                    ),
                  ),
                  // En Dashboard y Controles el Freno Remoto flotante tapaba botones
                  // críticos (misión, destinos, matriz táctil) al desplazar: se
                  // reserva su franja para que la lista termine encima.
                  if (_seccionesConFranjaFreno.contains(_indice))
                    const SizedBox(height: alturaFranjaFreno),
                ],
              ],
            ),
          ),
        ),
        floatingActionButton: tecnico
            ? FrenoRemotoButton(
                alPulsar: () => enviarOrden(context, servicio, 'frenar'),
              )
            : null,
        floatingActionButtonLocation: FloatingActionButtonLocation.endFloat,
        bottomNavigationBar: !tecnico
            ? null
            : Container(
                decoration: const BoxDecoration(
                  color: CockpitColors.surfaceLowest,
                  border: Border(
                    top: BorderSide(color: CockpitColors.outlineVariant),
                  ),
                ),
                child: Center(
                  heightFactor: 1,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      maxWidth: TelemetriaScreen.anchoMaximo,
                    ),
                    child: NavigationBar(
                      selectedIndex: _indice,
                      onDestinationSelected: (int i) =>
                          setState(() => _indice = i),
                      destinations: <Widget>[
                        for (int i = 0; i < _secciones.length; i++)
                          NavigationDestination(
                            icon: _icono(
                              _secciones[i].icono,
                              i == 3 ? pendientes : 0,
                            ),
                            selectedIcon: _icono(
                              _secciones[i].iconoActivo,
                              i == 3 ? pendientes : 0,
                            ),
                            label: _secciones[i].nombre,
                            tooltip: '',
                          ),
                      ],
                    ),
                  ),
                ),
              ),
      ),
    );
  }

  /// Icono de la barra; en Alertas lleva el contador de alertas sin reconocer.
  Widget _icono(IconData icono, int contador) {
    if (contador <= 0) return Icon(icono);
    return Badge(
      label: Text('$contador'),
      backgroundColor: CockpitColors.error,
      textColor: const Color(0xFF690005),
      textStyle: CockpitText.telemetrySm.copyWith(fontWeight: FontWeight.w700),
      child: Icon(icono),
    );
  }
}

/// Barra superior: marca, estado del enlace, batería y acceso a la conexión.
class CockpitAppBar extends StatelessWidget implements PreferredSizeWidget {
  const CockpitAppBar({
    super.key,
    required this.servicio,
    required this.seccion,
    required this.alAjustes,
    this.alPerfil,
    this.rol,
    this.tecnico = true,
  });

  /// Tipo de cuenta activa: el botón de Perfil lo muestra (`Admin` / `User`).
  final RolUsuario? rol;

  final MqttService servicio;
  final String seccion;

  /// Abre la conexión MQTT; si es `null` el botón no se muestra.
  final VoidCallback? alAjustes;

  /// Muestra la batería (telemetría): solo en la vista técnica.
  final bool tecnico;

  /// Abre el Perfil; si es `null` el botón no se muestra.
  final VoidCallback? alPerfil;

  @override
  Size get preferredSize => const Size.fromHeight(64);

  @override
  Widget build(BuildContext context) {
    final enlace = estadoEnlace(servicio);
    final Estado? e = servicio.ultimoEstado;
    final bool sinSenal = estadoSinSenal(e);

    return Material(
      color: CockpitColors.surfaceLowest,
      child: SafeArea(
        bottom: false,
        child: SizedBox(
          height: 64,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: TelemetriaScreen.anchoMaximo,
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  children: <Widget>[
                    Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        color: CockpitColors.primaryTonal,
                        borderRadius: BorderRadius.circular(CockpitRadius.lg),
                        border: Border.all(
                          color: CockpitColors.primary.withValues(alpha: 0.5),
                        ),
                      ),
                      child: const Icon(
                        Icons.smart_toy_outlined,
                        size: 20,
                        color: CockpitColors.primary,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          const Text(
                            'TG ROBOT UCAB',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontFamily: CockpitText.sans,
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                              letterSpacing: 0.2,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Row(
                            children: <Widget>[
                              Container(
                                width: 8,
                                height: 8,
                                decoration: BoxDecoration(
                                  color: enlace.color,
                                  shape: BoxShape.circle,
                                  boxShadow: <BoxShadow>[
                                    BoxShadow(
                                      color: enlace.color.withValues(
                                        alpha: 0.6,
                                      ),
                                      blurRadius: 5,
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 6),
                              Flexible(
                                child: Text(
                                  '${enlace.texto} · $seccion',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: CockpitText.telemetrySm.copyWith(
                                    color: CockpitColors.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    if (tecnico) ...<Widget>[
                      const SizedBox(width: 8),
                      _PildoraBateria(estado: sinSenal ? null : e),
                    ],
                    if (alAjustes != null) ...<Widget>[
                      const SizedBox(width: 6),
                      _BotonBarra(
                        etiqueta: 'Conexión y broker MQTT',
                        icono: Icons.tune,
                        alPulsar: alAjustes!,
                        clave: const Key('boton-conexion'),
                      ),
                    ],
                    if (alPerfil != null) ...<Widget>[
                      const SizedBox(width: 6),
                      BotonRolPerfil(rol: rol, alPulsar: alPerfil!),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Botón de la esquina superior derecha: abre el Perfil y muestra de un
/// vistazo el **tipo de cuenta activa** — `Admin` (escudo, acento ámbar) o
/// `User` (persona, acento cian). Alto de 44 px (target táctil).
class BotonRolPerfil extends StatelessWidget {
  const BotonRolPerfil({super.key, required this.rol, required this.alPulsar});

  /// Rol activo; `null` muestra solo el icono genérico de Perfil.
  final RolUsuario? rol;
  final VoidCallback alPulsar;

  @override
  Widget build(BuildContext context) {
    final RolUsuario? r = rol;
    final bool admin = r == RolUsuario.administrador;
    final Color acento = r == null
        ? CockpitColors.onSurface
        : (admin ? CockpitColors.warning : CockpitColors.primary);
    final String etiqueta = r == null ? '' : (admin ? 'Admin' : 'User');
    return Semantics(
      button: true,
      label: r == null ? 'Perfil' : 'Perfil · cuenta $etiqueta',
      excludeSemantics: true,
      child: Material(
        color: r == null
            ? CockpitColors.surfaceHigh
            : acento.withValues(alpha: 0.12),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(CockpitRadius.lg),
          side: BorderSide(
            color: r == null
                ? Colors.transparent
                : acento.withValues(alpha: 0.55),
          ),
        ),
        child: InkWell(
          key: const Key('boton-perfil'),
          borderRadius: BorderRadius.circular(CockpitRadius.lg),
          onTap: alPulsar,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: r == null ? 0 : 10),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  Icon(
                    r == null
                        ? Icons.person_outline
                        : (admin
                              ? Icons.admin_panel_settings_outlined
                              : Icons.person),
                    key: const Key('boton-perfil-icono'),
                    size: 20,
                    color: acento,
                  ),
                  if (r != null) ...<Widget>[
                    const SizedBox(width: 6),
                    Text(
                      etiqueta,
                      key: const Key('boton-perfil-rol'),
                      style: CockpitText.labelMd.copyWith(color: acento),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Botón cuadrado de 44 px de la barra superior (conexión y perfil).
class _BotonBarra extends StatelessWidget {
  const _BotonBarra({
    required this.etiqueta,
    required this.icono,
    required this.alPulsar,
    this.clave,
  });

  final String etiqueta;
  final IconData icono;
  final VoidCallback alPulsar;
  final Key? clave;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: etiqueta,
      child: Material(
        color: CockpitColors.surfaceHigh,
        borderRadius: BorderRadius.circular(CockpitRadius.lg),
        child: InkWell(
          key: clave,
          borderRadius: BorderRadius.circular(CockpitRadius.lg),
          onTap: alPulsar,
          child: SizedBox(
            width: 44,
            height: 44,
            child: Icon(icono, color: CockpitColors.onSurface),
          ),
        ),
      ),
    );
  }
}

/// Pastilla de batería de la barra superior (`94 %`).
class _PildoraBateria extends StatelessWidget {
  const _PildoraBateria({required this.estado});

  final Estado? estado;

  @override
  Widget build(BuildContext context) {
    final Estado? e = estado;
    final NivelBateria nivel = nivelBateria(e);
    final Color color = e == null
        ? CockpitColors.outline
        : (nivel == NivelBateria.corte ||
                  nivel == NivelBateria.aviso ||
                  e.bateriaBaja
              ? CockpitColors.hazard
              : (e.bateria <= 40 ? CockpitColors.warning : CockpitColors.ok));
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: CockpitColors.surfaceContainer,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(
            e == null ? Icons.battery_unknown : Icons.battery_charging_full,
            size: 16,
            color: color,
          ),
          const SizedBox(width: 4),
          Text(
            e == null ? '—' : '${e.bateria}%',
            style: CockpitText.labelMd.copyWith(
              color: CockpitColors.onSurface,
              fontFeatures: CockpitText.tabular,
            ),
          ),
        ],
      ),
    );
  }
}

/// Franja visible mientras el Modo Demo está activo, para no confundir los
/// datos simulados con telemetría real.
class _FranjaDemo extends StatelessWidget {
  const _FranjaDemo();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      color: CockpitColors.secondaryContainer.withValues(alpha: 0.22),
      child: Row(
        children: <Widget>[
          const Icon(
            Icons.science_outlined,
            size: 16,
            color: CockpitColors.secondary,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'MODO DEMO · datos simulados, sin red ni robot',
              style: CockpitText.telemetrySm.copyWith(
                color: CockpitColors.secondary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
