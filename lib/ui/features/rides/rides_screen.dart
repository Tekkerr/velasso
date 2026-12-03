import 'package:fl_chart/fl_chart.dart';
import 'package:material_ui/material_ui.dart';
import 'package:velasso/core/utils/formatters.dart';
import 'package:velasso/domain/models/parsed_ride.dart';
import 'package:velasso/domain/models/territory_models.dart';
import 'package:velasso/ui/core/velasso_theme.dart';
import 'package:velasso/ui/features/rides/rides_view_model.dart';

class RidesScreen extends StatefulWidget {
  const RidesScreen({super.key, required this.viewModel});

  final RidesViewModel viewModel;

  @override
  State<RidesScreen> createState() => _RidesScreenState();
}

class _RidesScreenState extends State<RidesScreen> {
  @override
  void initState() {
    super.initState();
    widget.viewModel.loadRides();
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
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  'Пока нет загруженных тренировок. Импортируйте .FIT или .GPX на вкладке «Карта».',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: c.mutedInk),
                ),
              ),
            );
          }

          return LayoutBuilder(
            builder: (context, constraints) {
              final isWide = constraints.maxWidth >= 820;
              if (isWide) {
                return Row(
                  children: <Widget>[
                    SizedBox(
                      width: 340,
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
                              isDemo: vm.isShowingDemoRide,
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
                      builder: (_) => Scaffold(
                        appBar: AppBar(title: Text(ride.title)),
                        body: _RideDetailPane(
                          ride: ride,
                          isDemo: vm.isShowingDemoRide,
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
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          r.title,
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 15,
                            color: c.ink,
                          ),
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: c.emerald.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          r.source.toUpperCase(),
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: c.emerald,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '${formatDistance(r.distanceM)} · ${formatDuration(r.durationSec)} · ${r.avgSpeedKmh?.toStringAsFixed(1) ?? "0.0"} км/ч',
                    style: VelassoTheme.tabularMetricStyle.copyWith(
                      fontSize: 13,
                      color: c.mutedInk,
                    ),
                  ),
                  if (r.capturedAreaM2 > 0) ...<Widget>[
                    const SizedBox(height: 6),
                    Text(
                      '+${formatArea(r.capturedAreaM2)} территории'
                      '${r.stolenAreaM2 > 0 ? " · отбито ${formatArea(r.stolenAreaM2)}" : ""}',
                      style: VelassoTheme.tabularMetricStyle.copyWith(
                        fontSize: 13,
                        color: c.emerald,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _RideDetailPane extends StatelessWidget {
  const _RideDetailPane({required this.ride, required this.isDemo});

  final RideRecord ride;
  final bool isDemo;

  @override
  Widget build(BuildContext context) {
    final c = context.velasso;
    final samples = ride.telemetrySamples;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: <Widget>[
        if (isDemo)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Text(
                  'Показан демонстрационный заезд. Войдите в профиль и загрузите свой .FIT или .GPX, чтобы видеть живые данные.',
                  style: TextStyle(fontSize: 13, color: c.mutedInk),
                ),
              ),
            ),
          ),
        // Combat capture summary
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        'Боевая сводка захвата',
                        style: TextStyle(fontSize: 13, color: c.mutedInk),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '+${formatArea(ride.capturedAreaM2)}',
                        style: VelassoTheme.tabularMetricStyle.copyWith(
                          fontSize: 26,
                          color: c.emerald,
                        ),
                      ),
                    ],
                  ),
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: <Widget>[
                    Text(
                      'Отбито у соперников',
                      style: TextStyle(fontSize: 13, color: c.mutedInk),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      formatArea(ride.stolenAreaM2),
                      style: VelassoTheme.tabularMetricStyle.copyWith(
                        fontSize: 20,
                        color: c.rivalPurple,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        // 6 telemetry cards
        GridView.count(
          crossAxisCount: 2,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 10,
          crossAxisSpacing: 10,
          childAspectRatio: 2.3,
          children: <Widget>[
            _MetricCard(
              label: 'Дистанция',
              value: formatDistance(ride.distanceM),
              accent: c.ink,
            ),
            _MetricCard(
              label: 'Средняя скорость',
              value: '${ride.avgSpeedKmh?.toStringAsFixed(1) ?? "—"} км/ч',
              accent: c.cyan,
            ),
            _MetricCard(
              label: 'Пульс (ср / макс)',
              value: ride.avgHr != null
                  ? '${ride.avgHr} / ${ride.maxHr ?? ride.avgHr} уд/м'
                  : 'нет датчика',
              accent: c.heartCoral,
            ),
            _MetricCard(
              label: 'Набор высоты',
              value: ride.elevationGainM != null
                  ? '+${ride.elevationGainM!.round()} м'
                  : '—',
              accent: c.emerald,
            ),
            _MetricCard(
              label: 'Мощность (ср)',
              value: ride.avgPowerW != null ? '${ride.avgPowerW} Вт' : 'нет датчика',
              accent: c.ink,
            ),
            _MetricCard(
              label: 'Каденс (ср)',
              value: ride.avgCadence != null ? '${ride.avgCadence} об/м' : 'нет датчика',
              accent: c.ink,
            ),
          ],
        ),
        const SizedBox(height: 14),
        if (samples.length >= 2) ...<Widget>[
          _TelemetryChartCard(
            title: 'Скорость (км/ч) и профиль высоты',
            samples: samples,
            isHeartRate: false,
          ),
          const SizedBox(height: 12),
          if (samples.any((s) => s.hrBpm != null))
            _TelemetryChartCard(
              title: 'Пульс и зоны нагрузки (уд/мин)',
              samples: samples,
              isHeartRate: true,
            ),
        ],
      ],
    );
  }
}

class _MetricCard extends StatelessWidget {
  const _MetricCard({
    required this.label,
    required this.value,
    required this.accent,
  });

  final String label;
  final String value;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final c = context.velasso;
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            Text(label, style: TextStyle(fontSize: 12, color: c.mutedInk)),
            const SizedBox(height: 4),
            Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: VelassoTheme.tabularMetricStyle.copyWith(
                fontSize: 16,
                color: accent,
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

  @override
  Widget build(BuildContext context) {
    final c = context.velasso;
    final primarySpots = <FlSpot>[];
    final secondarySpots = <FlSpot>[];

    for (var i = 0; i < samples.length; i++) {
      final s = samples[i];
      final x = (s.elapsedSec / 60.0);
      if (isHeartRate) {
        if (s.hrBpm != null) {
          primarySpots.add(FlSpot(x, s.hrBpm!.toDouble()));
        }
      } else {
        if (s.speedKmh != null) {
          primarySpots.add(FlSpot(x, s.speedKmh!));
        }
        if (s.elevationM != null) {
          secondarySpots.add(FlSpot(x, s.elevationM! / 10.0));
        }
      }
    }

    if (primarySpots.length < 2) {
      return const SizedBox.shrink();
    }

    final lineColor = isHeartRate ? c.heartCoral : c.cyan;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              title,
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 14,
                color: c.ink,
              ),
            ),
            const SizedBox(height: 14),
            SizedBox(
              height: 170,
              child: LineChart(
                LineChartData(
                  gridData: FlGridData(
                    show: true,
                    drawVerticalLine: false,
                    getDrawingHorizontalLine: (_) => FlLine(
                      color: c.border,
                      strokeWidth: 1,
                    ),
                  ),
                  titlesData: FlTitlesData(
                    topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                    rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                    bottomTitles: AxisTitles(
                      sideTitles: SideTitles(
                        showTitles: true,
                        reservedSize: 24,
                        getTitlesWidget: (v, _) => Text(
                          '${v.round()}м',
                          style: TextStyle(fontSize: 11, color: c.mutedInk),
                        ),
                      ),
                    ),
                    leftTitles: AxisTitles(
                      sideTitles: SideTitles(
                        showTitles: true,
                        reservedSize: 38,
                        getTitlesWidget: (v, _) => Text(
                          v.round().toString(),
                          style: TextStyle(fontSize: 11, color: c.mutedInk),
                        ),
                      ),
                    ),
                  ),
                  borderData: FlBorderData(show: false),
                  lineBarsData: <LineChartBarData>[
                    if (!isHeartRate && secondarySpots.length >= 2)
                      LineChartBarData(
                        spots: secondarySpots,
                        isCurved: true,
                        color: c.emerald.withValues(alpha: 0.45),
                        barWidth: 2,
                        dotData: const FlDotData(show: false),
                        belowBarData: BarAreaData(
                          show: true,
                          color: c.emerald.withValues(alpha: 0.10),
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
