import 'package:flutter/material.dart';

import '../../core/theme/cockpit_theme.dart';
import '../telemetria/cockpit_ui.dart';
import 'escaneo_pista.dart';

/// Colores de los segmentos, iguales al Gemelo Digital (`P05`):
/// `S1` cian, `S2` ámbar y `S3` violeta.
const List<Color> coloresSegmentoEscaneo = <Color>[
  Color(0xFF22D3EE),
  Color(0xFFFBBF24),
  Color(0xFFA78BFA),
];

Color colorSegmentoEscaneo(int i) =>
    coloresSegmentoEscaneo[i.clamp(0, coloresSegmentoEscaneo.length - 1)];

String _m(double v, [int d = 2]) => v.toStringAsFixed(d).replaceAll('.', ',');

/// **Análisis de datos del escaneo** (como «Ingeniería / Datos» de `P05`):
/// progreso de los 5 escaneos, resumen del recorrido y desglose por segmento.
class PanelAnalisisEscaneo extends StatelessWidget {
  const PanelAnalisisEscaneo({super.key, required this.escaneo});

  final EscaneoPista escaneo;

  @override
  Widget build(BuildContext context) {
    final EscaneoPista e = escaneo;
    final List<AnalisisSegmento> segs = e.analisisSegmentos;
    return CockpitCard(
      key: const Key('escaneo-analisis'),
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SectionLabel(
            icono: Icons.analytics_outlined,
            etiqueta: 'Análisis de datos',
            trailing: StatusPill(
              key: const Key('escaneo-calibracion-estado'),
              texto: e.completado
                  ? e.estadoCalibracion.toUpperCase()
                  : 'ESCANEO ${e.estadoCalibracion}',
              color: e.completado ? CockpitColors.ok : CockpitColors.primary,
            ),
          ),
          const SizedBox(height: 10),
          _Progreso(escaneo: e),
          const SizedBox(height: 12),
          Text(
            'RESUMEN DEL RECORRIDO',
            style: CockpitText.telemetrySm.copyWith(
              color: CockpitColors.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: <Widget>[
              Expanded(
                child: CockpitCell(
                  key: const Key('escaneo-kpi-longitud'),
                  etiqueta: 'Longitud',
                  valor: _m(e.largoMedidoM ?? e.largoEstimadoM),
                  unidad: 'm',
                  tamano: 18,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: CockpitCell(
                  key: const Key('escaneo-kpi-tiempo'),
                  etiqueta: 'Tiempo',
                  valor: _m(e.tiempoTotalS, 1),
                  unidad: 's',
                  tamano: 18,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: <Widget>[
              Expanded(
                child: CockpitCell(
                  key: const Key('escaneo-kpi-velocidad'),
                  etiqueta: 'Vel. media',
                  valor: _m(e.velocidadMediaMs, 3),
                  unidad: 'm/s',
                  tamano: 18,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: CockpitCell(
                  key: const Key('escaneo-kpi-puntos'),
                  etiqueta: 'Puntos',
                  valor: '${e.puntosMuestreados}',
                  tamano: 18,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            'DESGLOSE POR SEGMENTO',
            style: CockpitText.telemetrySm.copyWith(
              color: CockpitColors.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 6),
          if (segs.isEmpty)
            Text(
              'Los segmentos S1, S2 y S3 se definen en el Escaneo 2/5.',
              key: const Key('escaneo-seg-pendientes'),
              style: CockpitText.bodySm.copyWith(
                color: CockpitColors.onSurfaceVariant,
              ),
            )
          else ...<Widget>[
            if (e.tramoUnico)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(
                  'Ruta < 2,0 m: tramo único directo (sin subdividir).',
                  key: const Key('escaneo-tramo-unico'),
                  style: CockpitText.bodySm.copyWith(
                    color: CockpitColors.warning,
                  ),
                ),
              ),
            for (final AnalisisSegmento a in segs)
              _FilaSegmento(
                analisis: a,
                enCalibracion:
                    !a.verificado && e.segmentoEnCalibracion == a.indice,
              ),
          ],
        ],
      ),
    );
  }
}

/// Chips `1 → 2 → 3 → 4 → 5` de los escaneos (hecho, en curso, pendiente).
class _Progreso extends StatelessWidget {
  const _Progreso({required this.escaneo});

  final EscaneoPista escaneo;

  @override
  Widget build(BuildContext context) {
    final int hechos = escaneo.escaneosCompletados;
    return Row(
      children: <Widget>[
        for (int n = 1; n <= EscaneoPista.totalEscaneos; n++) ...<Widget>[
          if (n > 1)
            Expanded(
              child: Container(
                height: 2,
                color: n <= hechos + 1
                    ? CockpitColors.primary.withValues(alpha: 0.6)
                    : CockpitColors.outlineVariant,
              ),
            ),
          _Chip(
            numero: n,
            hecho: n <= hechos,
            actual: n == hechos + 1 && !escaneo.completado,
          ),
        ],
      ],
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({
    required this.numero,
    required this.hecho,
    required this.actual,
  });

  final int numero;
  final bool hecho;
  final bool actual;

  @override
  Widget build(BuildContext context) {
    final Color c = hecho
        ? CockpitColors.ok
        : (actual ? CockpitColors.primary : CockpitColors.outline);
    return Semantics(
      label:
          'Escaneo $numero de 5: ${hecho ? 'hecho' : (actual ? 'en curso' : 'pendiente')}',
      child: Container(
        key: Key('escaneo-chip-$numero'),
        width: 30,
        height: 30,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: hecho
              ? c.withValues(alpha: 0.18)
              : (actual ? c.withValues(alpha: 0.12) : Colors.transparent),
          border: Border.all(color: c, width: actual ? 2 : 1.2),
        ),
        child: hecho
            ? Icon(Icons.check, size: 16, color: c)
            : Text('$numero', style: CockpitText.labelMd.copyWith(color: c)),
      ),
    );
  }
}

class _FilaSegmento extends StatelessWidget {
  const _FilaSegmento({required this.analisis, required this.enCalibracion});

  final AnalisisSegmento analisis;
  final bool enCalibracion;

  @override
  Widget build(BuildContext context) {
    final AnalisisSegmento a = analisis;
    final Color color = colorSegmentoEscaneo(a.indice);
    final String estado = a.verificado
        ? 'Verificado'
        : (enCalibracion ? 'En calibración' : 'Pendiente');
    final Color colorEstado = a.verificado
        ? CockpitColors.ok
        : (enCalibracion ? CockpitColors.primary : CockpitColors.outline);
    return Container(
      key: Key('escaneo-seg-${a.id}'),
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: CockpitColors.surfaceContainer,
        borderRadius: BorderRadius.circular(CockpitRadius.md),
        border: Border(left: BorderSide(color: color, width: 3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Text(a.id, style: CockpitText.labelMd.copyWith(color: color)),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${_m(a.desdeM)}–${_m(a.hastaM)} m',
                  key: Key('escaneo-seg-${a.id}-rango'),
                  style: CockpitText.telemetrySm.copyWith(
                    color: CockpitColors.onSurface,
                  ),
                ),
              ),
              Text(
                estado,
                key: Key('escaneo-seg-${a.id}-estado'),
                style: CockpitText.bodySm.copyWith(
                  color: colorEstado,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            a.desviacionCm == null
                ? 'Pared media ${_m(a.paredMediaCm, 1)} cm · ${a.pasadas} '
                      '${a.pasadas == 1 ? 'pasada' : 'pasadas'}'
                : 'Pared media ${_m(a.paredMediaCm, 1)} cm · '
                      'desviación ${_m(a.desviacionCm!, 1)} cm · '
                      'consistencia ${_m(a.consistenciaPct!, 1)} % · '
                      '${a.pasadas} pasadas',
            key: Key('escaneo-seg-${a.id}-datos'),
            style: CockpitText.bodySm.copyWith(
              color: CockpitColors.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}
