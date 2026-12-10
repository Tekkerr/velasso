import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:velasso/core/utils/formatters.dart';
import 'package:velasso/domain/models/parsed_ride.dart';
import 'package:velasso/domain/models/territory_models.dart';
import 'package:velasso/ui/core/route_mini_map.dart';
import 'package:velasso/ui/core/velasso_theme.dart';
import 'package:velasso/ui/features/rides/rides_view_model.dart';

class RidesScreen extends StatefulWidget {
  const RidesScreen({
    super.key,
    required this.viewModel,
    this.onShowRideOnMap,
  });

  final RidesViewModel viewModel;
  final ValueChanged<RideRecord>? onShowRideOnMap;

  @override
  State<RidesScreen> createState() => _RidesScreenState();
}

class _RidesScreenState extends State<RidesScreen> {
  @override
  void initState() {
    super.initState();
    widget.viewModel.loadRides();
  }

  Future<void> _confirmAndDeleteRide(
    BuildContext context,
    RideRecord ride, {
    bool popOnSuccess = false,
  }) async {
    final c = context.velasso;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('Удалить заезд?'),
        content: Text(
          'Заезд «${ride.title}» будет удалён из истории, а захваченная им территория и километраж пересчитаются.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: c.heartCoral,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(dialogCtx).pop(true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;

    final ok = await widget.viewModel.deleteRide(ride);
    if (!context.mounted) return;
    if (ok) {
      if (popOnSuccess) {
        Navigator.of(context).pop();
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Заезд «${ride.title}» удалён')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.velasso;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Заезды и телеметрия'),
        actions: <Widget>[
          IconButton(
            tooltip: 'Обновить',
            onPressed: widget.viewModel.loadRides,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: widget.viewModel,
        builder: (context, _) {
          final vm = widget.viewModel;
          if (vm.isLoading && vm.rides.isEmpty) {
            return const Center(child: CircularProgressIndicator());
          }
          if (vm.rides.isEmpty) {
            final authed = vm.isAuthenticated;
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 420),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(
                        authed ? Icons.route_outlined : Icons.lock_outline,
                        size: 42,
                        color: c.mutedInk,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        authed
                            ? 'Пока нет сохранённых тренировок. Загрузите свой .FIT или .GPX на вкладке «Карта».'
                            : 'Войдите через Telegram, чтобы сохранять свои .FIT / .GPX заезды и смотреть подробную телеметрию.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: c.mutedInk, fontSize: 14),
                      ),
                      const SizedBox(height: 16),
                      FilledButton.icon(
                        onPressed: () => context.go(authed ? '/map' : '/profile'),
                        icon: Icon(authed ? Icons.upload_file : Icons.send_rounded),
                        label: Text(authed ? 'Импортировать .FIT / .GPX' : 'Войти через Telegram'),
                      ),
                    ],
                  ),
                ),
              ),
            );
          }

          return LayoutBuilder(
            builder: (context, constraints) {
              final isWide = constraints.maxWidth >= 820;
              if (isWide) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    SizedBox(
                      width: 330,
                      child: _RidesList(
                        rides: vm.rides,
                        selectedId: vm.selected?.id,
                        onTap: vm.selectRide,
                      ),
                    ),
                    const VerticalDivider(width: 1),
                    Expanded(
                      child: vm.selected != null
                          ? _RideDetailPane(
                              ride: vm.selected!,
                              onDeleteRide: (ride) =>
                                  _confirmAndDeleteRide(context, ride),
                              onShowOnMap: widget.onShowRideOnMap,
                            )
                          : const SizedBox.shrink(),
                    ),
                  ],
                );
              }

              return _RidesList(
                rides: vm.rides,
                selectedId: vm.selected?.id,
                onTap: (ride) {
                  vm.selectRide(ride);
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (routeContext) => Scaffold(
                        appBar: AppBar(title: Text(ride.title)),
                        body: _RideDetailPane(
                          ride: ride,
                          onDeleteRide: (r) => _confirmAndDeleteRide(
                            routeContext,
                            r,
                            popOnSuccess: true,
                          ),
                          onShowOnMap: widget.onShowRideOnMap != null
                              ? (r) {
                                  Navigator.of(routeContext).pop();
                                  widget.onShowRideOnMap!(r);
                                }
                              : null,
                        ),
                      ),
                    ),
                  );
                },
              );
            },
          );
        },
      ),
    );
  }
}

class _RidesList extends StatelessWidget {
  const _RidesList({
    required this.rides,
    required this.selectedId,
    required this.onTap,
  });

  final List<RideRecord> rides;
  final String? selectedId;
  final ValueChanged<RideRecord> onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.velasso;
    return ListView.separated(
      padding: const EdgeInsets.all(14),
      itemCount: rides.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (context, index) {
        final r = rides[index];
        final isSelected = r.id == selectedId;
        return Card(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(
              color: isSelected ? c.emerald : c.border,
              width: isSelected ? 1.6 : 1.0,
            ),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: () => onTap(r),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: <Widget>[
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                              decoration: BoxDecoration(
                                color: c.emerald.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(7),
                              ),
                              child: Text(
                                r.source.toUpperCase(),
                                style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700,
                                  color: c.emerald,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              _formatShortRideDate(r.startedAt),
                              style: VelassoTheme.tabularMetricStyle.copyWith(
                                fontSize: 11,
                                color: c.mutedInk,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          r.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 15,
                            color: c.ink,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '${formatDistance(r.distanceM)} · ${formatDuration(r.durationSec)} · ${r.avgSpeedKmh?.toStringAsFixed(1) ?? "0.0"} км/ч',
                          style: VelassoTheme.tabularMetricStyle.copyWith(
                            fontSize: 12,
                            color: c.mutedInk,
                          ),
                        ),
                        if (r.moderationStatus == 'manual_review') ...<Widget>[
                          const SizedBox(height: 4),
                          Text(
                            'На проверке модератора'
                            '${r.capturedAreaM2 > 0 ? " (${formatArea(r.capturedAreaM2)})" : ""}',
                            style: VelassoTheme.tabularMetricStyle.copyWith(
                              fontSize: 12,
                              color: const Color(0xFFD97706),
                            ),
                          ),
                        ] else if (r.moderationStatus == 'rejected') ...<Widget>[
                          const SizedBox(height: 4),
                          Text(
                            'Без захвата территории (античит)',
                            style: TextStyle(fontSize: 11, color: c.heartCoral),
                          ),
                        ] else if (r.capturedAreaM2 > 0) ...<Widget>[
                          const SizedBox(height: 4),
                          Text(
                            '+${formatArea(r.capturedAreaM2)}'
                            '${r.stolenAreaM2 > 0 ? " · отбито ${formatArea(r.stolenAreaM2)}" : ""}',
                            style: VelassoTheme.tabularMetricStyle.copyWith(
                              fontSize: 12,
                              color: c.emerald,
                            ),
                          ),
                        ] else ...<Widget>[
                          const SizedBox(height: 4),
                          Text(
                            'Незамкнутый трек (${r.startFinishGapM.round()} м)',
                            style: TextStyle(fontSize: 11, color: c.mutedInk),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  RouteMiniMapPreview(
                    points: r.routePoints,
                    polygons: r.polygons,
                    width: 72,
                    height: 72,
                    lineColor: c.cyan,
                    fillColor: r.capturedAreaM2 > 0 ? c.emerald : c.mutedInk,
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
  String _formatShortRideDate(DateTime dt) {
    final local = dt.toLocal();
    final d = local.day.toString().padLeft(2, '0');
    final m = local.month.toString().padLeft(2, '0');
    final h = local.hour.toString().padLeft(2, '0');
    final min = local.minute.toString().padLeft(2, '0');
    return '$d.$m · $h:$min';
  }
}

class _RideDetailPane extends StatelessWidget {
  const _RideDetailPane({
    required this.ride,
    required this.onDeleteRide,
    this.onShowOnMap,
  });

  final RideRecord ride;
  final ValueChanged<RideRecord> onDeleteRide;
  final ValueChanged<RideRecord>? onShowOnMap;

  String _formatRideDate(DateTime dt) {
    final local = dt.toLocal();
    final d = local.day.toString().padLeft(2, '0');
    final m = local.month.toString().padLeft(2, '0');
    final h = local.hour.toString().padLeft(2, '0');
    final min = local.minute.toString().padLeft(2, '0');
    return '$d.$m.${local.year} в $h:$min';
  }

  List<_MetricCardData> _buildMetricItems(VelassoColors c) {
    final items = <_MetricCardData>[
      _MetricCardData(
        label: 'Дистанция',
        value: formatDistance(ride.distanceM),
        icon: Icons.route_rounded,
        accent: c.ink,
      ),
      _MetricCardData(
        label: 'Время в пути',
        value: formatDuration(ride.durationSec),
        icon: Icons.timer_outlined,
        accent: c.ink,
      ),
      _MetricCardData(
        label: 'Средняя скорость',
        value: '${ride.avgSpeedKmh?.toStringAsFixed(1) ?? "0.0"} км/ч',
        sublabel: ride.maxSpeedKmh != null
            ? 'макс ${ride.maxSpeedKmh!.toStringAsFixed(1)} км/ч'
            : null,
        icon: Icons.speed_rounded,
        accent: c.cyan,
      ),
      _MetricCardData(
        label: 'Набор высоты',
        value: ride.elevationGainM != null
            ? '+${ride.elevationGainM!.round()} м'
            : '0 м',
        icon: Icons.terrain_rounded,
        accent: c.emerald,
      ),
    ];

    if (ride.avgHr != null) {
      items.add(
        _MetricCardData(
          label: 'Пульс',
          value: '${ride.avgHr} уд/м',
          sublabel: ride.maxHr != null ? 'макс ${ride.maxHr} уд/м' : null,
          icon: Icons.favorite_rounded,
          accent: c.heartCoral,
        ),
      );
    }
    if (ride.avgPowerW != null) {
      items.add(
        _MetricCardData(
          label: 'Мощность (ср)',
          value: '${ride.avgPowerW} Вт',
          icon: Icons.bolt_rounded,
          accent: const Color(0xFFEA580C),
        ),
      );
    }
    if (ride.avgCadence != null) {
      items.add(
        _MetricCardData(
          label: 'Каденс (ср)',
          value: '${ride.avgCadence} об/м',
          icon: Icons.autorenew_rounded,
          accent: c.ink,
        ),
      );
    }

    return items;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.velasso;
    final samples = ride.telemetrySamples;
    final metricItems = _buildMetricItems(c);

    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1080),
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: <Widget>[
            // Hero ride summary & territory capture card
            Card(
              child: Padding(
                padding: const EdgeInsets.all(18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                ride.title,
                                style: TextStyle(
                                  fontSize: 20,
                                  fontWeight: FontWeight.w800,
                                  color: c.ink,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                _formatRideDate(ride.startedAt),
                                style: TextStyle(fontSize: 13, color: c.mutedInk),
                              ),
                            ],
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                          decoration: BoxDecoration(
                            color: c.emerald.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            ride.source.toUpperCase(),
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: c.emerald,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        if (onShowOnMap != null)
                          IconButton(
                            tooltip: 'Показать трек на карте',
                            visualDensity: VisualDensity.compact,
                            onPressed: () => onShowOnMap!(ride),
                            icon: Icon(Icons.map_outlined, color: c.cyan),
                          ),
                        IconButton(
                          tooltip: 'Удалить заезд',
                          visualDensity: VisualDensity.compact,
                          onPressed: () => onDeleteRide(ride),
                          icon: Icon(Icons.delete_outline, color: c.heartCoral),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    Divider(height: 1, color: c.border),
                    const SizedBox(height: 14),
                    Wrap(
                      spacing: 24,
                      runSpacing: 12,
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: <Widget>[
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Container(
                              width: 40,
                              height: 40,
                              decoration: BoxDecoration(
                                color: c.emerald.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(11),
                              ),
                              child: Icon(Icons.layers_rounded, color: c.emerald, size: 22),
                            ),
                            const SizedBox(width: 12),
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Text(
                                  'Захвачено территории',
                                  style: TextStyle(fontSize: 12, color: c.mutedInk),
                                ),
                                Text(
                                  ride.capturedAreaM2 > 0
                                      ? '+${formatArea(ride.capturedAreaM2)}'
                                      : 'Без замкнутого контура',
                                  style: VelassoTheme.tabularMetricStyle.copyWith(
                                    fontSize: ride.capturedAreaM2 > 0 ? 24 : 15,
                                    color: ride.capturedAreaM2 > 0 ? c.emerald : c.mutedInk,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              'Отбито у соперников',
                              style: TextStyle(fontSize: 12, color: c.mutedInk),
                            ),
                            Text(
                              formatArea(ride.stolenAreaM2),
                              style: VelassoTheme.tabularMetricStyle.copyWith(
                                fontSize: 20,
                                color: ride.stolenAreaM2 > 0 ? c.rivalPurple : c.mutedInk,
                              ),
                            ),
                          ],
                        ),
                        if (onShowOnMap != null)
                          OutlinedButton.icon(
                            onPressed: () => onShowOnMap!(ride),
                            icon: Icon(Icons.map_outlined, size: 17, color: c.cyan),
                            label: const Text('Показать на карте'),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 14),

            if (ride.routePoints.length >= 2 || ride.polygons.isNotEmpty) ...<Widget>[
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      RouteMiniMapPreview(
                        points: ride.routePoints,
                        polygons: ride.polygons,
                        width: double.infinity,
                        height: 184,
                        showEndpoints: true,
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 14,
                        runSpacing: 6,
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: <Widget>[
                          Text(
                            'Старт–финиш: ${ride.startFinishGapM.round()} м',
                            style: VelassoTheme.tabularMetricStyle.copyWith(
                              fontSize: 12,
                              color: c.mutedInk,
                            ),
                          ),
                          Wrap(
                            spacing: 12,
                            children: <Widget>[
                              _ChartLegendPill(color: c.emerald, label: 'Старт'),
                              const _ChartLegendPill(
                                color: Color(0xFFEA580C),
                                label: 'Финиш',
                              ),
                              _ChartLegendPill(color: c.cyan, label: 'Маршрут'),
                            ],
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 14),
            ],

            // Fixed-height responsive grid (no giant empty stretched boxes)
            LayoutBuilder(
              builder: (context, constraints) {
                final w = constraints.maxWidth;
                final cols = w >= 880 && metricItems.length <= 4
                    ? 4
                    : (w >= 640 ? 3 : 2);
                return GridView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: metricItems.length,
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: cols,
                    mainAxisSpacing: 10,
                    crossAxisSpacing: 10,
                    mainAxisExtent: 92,
                  ),
                  itemBuilder: (context, i) => _MetricCard(data: metricItems[i]),
                );
              },
            ),
            const SizedBox(height: 16),

            if (samples.length >= 2) ...<Widget>[
              _TelemetryChartCard(
                title: 'Скорость и рельеф по дистанции',
                samples: samples,
                isHeartRate: false,
              ),
              const SizedBox(height: 14),
              if (samples.any((s) => s.hrBpm != null))
                _TelemetryChartCard(
                  title: 'Пульс (уд/мин)',
                  samples: samples,
                  isHeartRate: true,
                ),
            ],
          ],
        ),
      ),
    );
  }
}

class _MetricCardData {
  const _MetricCardData({
    required this.label,
    required this.value,
    required this.icon,
    required this.accent,
    this.sublabel,
  });

  final String label;
  final String value;
  final String? sublabel;
  final IconData icon;
  final Color accent;
}

class _MetricCard extends StatelessWidget {
  const _MetricCard({required this.data});

  final _MetricCardData data;

  @override
  Widget build(BuildContext context) {
    final c = context.velasso;
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: <Widget>[
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: data.accent.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(data.icon, size: 19, color: data.accent),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  Text(
                    data.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: c.mutedInk),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    data.value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: VelassoTheme.tabularMetricStyle.copyWith(
                      fontSize: 19,
                      color: data.accent,
                    ),
                  ),
                  if (data.sublabel != null)
                    Text(
                      data.sublabel!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11, color: c.mutedInk),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TelemetryChartCard extends StatelessWidget {
  const _TelemetryChartCard({
    required this.title,
    required this.samples,
    required this.isHeartRate,
  });

  final String title;
  final List<TelemetrySample> samples;
  final bool isHeartRate;

  double _pickTimeInterval(double maxMinutes) {
    if (maxMinutes <= 15) return 5;
    if (maxMinutes <= 45) return 10;
    if (maxMinutes <= 90) return 15;
    if (maxMinutes <= 180) return 30;
    return 60;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.velasso;
    final primarySpots = <FlSpot>[];
    final rawElevPoints = <({double x, double elev})>[];

    var maxX = 0.0;
    for (final s in samples) {
      final x = s.elapsedSec / 60.0;
      maxX = math.max(maxX, x);
      if (isHeartRate) {
        if (s.hrBpm != null) {
          primarySpots.add(FlSpot(x, s.hrBpm!.toDouble()));
        }
      } else {
        if (s.speedKmh != null) {
          primarySpots.add(FlSpot(x, s.speedKmh!));
        }
        if (s.elevationM != null) {
          rawElevPoints.add((x: x, elev: s.elevationM!));
        }
      }
    }

    if (primarySpots.length < 2) {
      return const SizedBox.shrink();
    }

    var minY = primarySpots.first.y;
    var maxY = primarySpots.first.y;
    for (final pt in primarySpots) {
      minY = math.min(minY, pt.y);
      maxY = math.max(maxY, pt.y);
    }
    final rawSpan = (maxY - minY).abs();
    final pad = math.max(rawSpan * 0.16, isHeartRate ? 8.0 : 3.0);
    final plotMinY = math.max(0.0, (minY - pad).floorToDouble());
    final plotMaxY = (maxY + pad).ceilToDouble();
    final plotSpan = math.max(1.0, plotMaxY - plotMinY);

    // Normalize elevation cleanly into the lower 45% band of the speed chart.
    final secondarySpots = <FlSpot>[];
    double? minElev;
    double? maxElev;
    if (!isHeartRate && rawElevPoints.length >= 2) {
      var eMin = rawElevPoints.first.elev;
      var eMax = rawElevPoints.first.elev;
      for (final p in rawElevPoints) {
        eMin = math.min(eMin, p.elev);
        eMax = math.max(eMax, p.elev);
      }
      minElev = eMin;
      maxElev = eMax;
      final eSpan = math.max(1.0, eMax - eMin);
      for (final p in rawElevPoints) {
        final normalized = plotMinY + ((p.elev - eMin) / eSpan) * (plotSpan * 0.45);
        secondarySpots.add(FlSpot(p.x, normalized));
      }
    }

    final hasElevationBand = secondarySpots.length >= 2 && minElev != null && maxElev != null;
    final xInterval = _pickTimeInterval(maxX);
    final yInterval = math.max(1.0, (plotSpan / 4.0).roundToDouble());
    final lineColor = isHeartRate ? c.heartCoral : c.cyan;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Wrap(
              spacing: 12,
              runSpacing: 6,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                Text(
                  title,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                    color: c.ink,
                  ),
                ),
                Wrap(
                  spacing: 12,
                  children: <Widget>[
                    _ChartLegendPill(
                      color: lineColor,
                      label: isHeartRate ? 'ЧСС (уд/мин)' : 'Скорость (км/ч)',
                    ),
                    if (hasElevationBand)
                      _ChartLegendPill(
                        color: c.emerald,
                        label: 'Высота ${minElev.round()}–${maxElev.round()} м',
                      ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 16),
            SizedBox(
              height: 210,
              child: LineChart(
                LineChartData(
                  minX: 0,
                  maxX: math.max(1.0, maxX),
                  minY: plotMinY,
                  maxY: plotMaxY,
                  gridData: FlGridData(
                    show: true,
                    drawVerticalLine: false,
                    horizontalInterval: yInterval,
                    getDrawingHorizontalLine: (_) => FlLine(
                      color: c.border,
                      strokeWidth: 1,
                    ),
                  ),
                  lineTouchData: LineTouchData(
                    touchTooltipData: LineTouchTooltipData(
                      getTooltipColor: (_) => c.surface,
                      tooltipBorder: BorderSide(color: c.border),
                      getTooltipItems: (touchedSpots) {
                        return touchedSpots.map((spot) {
                          final isElevBar = hasElevationBand && spot.barIndex == 0;
                          if (isElevBar) {
                            final eSpan = math.max(1.0, maxElev! - minElev!);
                            final meters =
                                minElev + ((spot.y - plotMinY) / (plotSpan * 0.45)) * eSpan;
                            return LineTooltipItem(
                              '${meters.round()} м · ${spot.x.round()} мин',
                              TextStyle(
                                color: c.emerald,
                                fontWeight: FontWeight.w700,
                                fontSize: 12,
                              ),
                            );
                          }
                          final unit = isHeartRate ? 'уд/м' : 'км/ч';
                          final valStr = isHeartRate
                              ? spot.y.round().toString()
                              : spot.y.toStringAsFixed(1);
                          return LineTooltipItem(
                            '$valStr $unit · ${spot.x.round()} мин',
                            TextStyle(
                              color: lineColor,
                              fontWeight: FontWeight.w700,
                              fontSize: 12,
                            ),
                          );
                        }).toList(growable: false);
                      },
                    ),
                  ),
                  titlesData: FlTitlesData(
                    topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                    rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                    bottomTitles: AxisTitles(
                      sideTitles: SideTitles(
                        showTitles: true,
                        reservedSize: 28,
                        interval: xInterval,
                        getTitlesWidget: (v, meta) {
                          if (v > 0 &&
                              (v - meta.max).abs() < 0.01 &&
                              (meta.max % xInterval) != 0 &&
                              (meta.max - (meta.max ~/ xInterval) * xInterval) < xInterval * 0.45) {
                            return const SizedBox.shrink();
                          }
                          return Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: Text(
                              '${v.round()} мин',
                              style: TextStyle(fontSize: 11, color: c.mutedInk),
                            ),
                          );
                        },
                      ),
                    ),
                    leftTitles: AxisTitles(
                      sideTitles: SideTitles(
                        showTitles: true,
                        reservedSize: 40,
                        interval: yInterval,
                        getTitlesWidget: (v, _) => Text(
                          v.round().toString(),
                          style: TextStyle(fontSize: 11, color: c.mutedInk),
                        ),
                      ),
                    ),
                  ),
                  borderData: FlBorderData(show: false),
                  lineBarsData: <LineChartBarData>[
                    if (hasElevationBand)
                      LineChartBarData(
                        spots: secondarySpots,
                        isCurved: true,
                        color: c.emerald.withValues(alpha: 0.55),
                        barWidth: 2,
                        dotData: const FlDotData(show: false),
                        belowBarData: BarAreaData(
                          show: true,
                          color: c.emerald.withValues(alpha: 0.12),
                        ),
                      ),
                    LineChartBarData(
                      spots: primarySpots,
                      isCurved: true,
                      color: lineColor,
                      barWidth: 2.8,
                      dotData: const FlDotData(show: false),
                      belowBarData: BarAreaData(
                        show: true,
                        color: lineColor.withValues(alpha: 0.14),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ChartLegendPill extends StatelessWidget {
  const _ChartLegendPill({required this.color, required this.label});

  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) {
    final c = context.velasso;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 6),
        Text(
          label,
          style: TextStyle(fontSize: 12, color: c.mutedInk, fontWeight: FontWeight.w600),
        ),
      ],
    );
  }
}
