import 'package:material_ui/material_ui.dart';
import 'package:velasso/core/utils/formatters.dart';
import 'package:velasso/data/repositories/velasso_repository.dart';
import 'package:velasso/ui/core/velasso_theme.dart';
import 'package:velasso/ui/features/record/record_view_model.dart';

class RecordScreen extends StatelessWidget {
  const RecordScreen({
    super.key,
    required this.viewModel,
    required this.onRidePrepared,
  });

  final RecordViewModel viewModel;
  final ValueChanged<ParsedRideWithLoop> onRidePrepared;

  @override
  Widget build(BuildContext context) {
    final c = context.velasso;

    return Scaffold(
      appBar: AppBar(title: const Text('Велокомпьютер GPS')),
      body: ListenableBuilder(
        listenable: viewModel,
        builder: (context, _) {
          final gap = viewModel.distanceToStartM;
          final readyToClose = viewModel.isWithinClosureRadius;

          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: ListView(
                padding: const EdgeInsets.all(20),
                children: <Widget>[
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 20),
                      child: Column(
                        children: <Widget>[
                          Text(
                            'Текущая скорость',
                            style: TextStyle(color: c.mutedInk, fontSize: 14),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            viewModel.currentSpeedKmh.toStringAsFixed(1),
                            style: VelassoTheme.tabularMetricStyle.copyWith(
                              fontSize: 64,
                              height: 1.0,
                              color: c.ink,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'км/ч',
                            style: TextStyle(color: c.mutedInk, fontSize: 16),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: _TelemetryTile(
                          label: 'Дистанция',
                          value: formatDistance(viewModel.distanceM),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: _TelemetryTile(
                          label: 'Время',
                          value: formatDuration(viewModel.elapsedSec),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: _TelemetryTile(
                          label: viewModel.currentAccuracyM != null
                              ? 'GPS (±${viewModel.currentAccuracyM!.round()} м)'
                              : 'GPS точки',
                          value: '${viewModel.points.length}',
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Row(
                        children: <Widget>[
                          Icon(
                            readyToClose ? Icons.check_circle : Icons.route_outlined,
                            color: readyToClose ? c.emerald : c.cyan,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              gap == null
                                  ? 'Нажмите «Старт», чтобы начать запись петли.'
                                  : readyToClose
                                      ? 'До старта ${gap.round()} м: при финише петля замкнётся!'
                                      : 'До точки старта: ${gap.round()} м (петля замыкается при ≤ 300 м, Smart Arc ≤ 25% пути или пересечении следа).',
                              style: TextStyle(color: c.ink, fontSize: 14),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (viewModel.hasMockedFix) ...<Widget>[
                    const SizedBox(height: 12),
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Row(
                          children: <Widget>[
                            Icon(Icons.gpp_bad_outlined, color: c.heartCoral),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                'Обнаружена подмена геолокации (Mock GPS): такой трек не сможет захватить территорию на карте.',
                                style: TextStyle(color: c.heartCoral, fontSize: 13),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                  if (viewModel.statusError != null) ...<Widget>[
                    const SizedBox(height: 12),
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Text(
                          viewModel.statusError!,
                          style: TextStyle(color: c.heartCoral),
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 20),
                  if (!viewModel.isRecording)
                    FilledButton.icon(
                      onPressed: viewModel.startRecording,
                      icon: const Icon(Icons.play_arrow),
                      label: const Text('Старт записи маршрута'),
                    )
                  else
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: viewModel.togglePause,
                            icon: Icon(
                              viewModel.isPaused ? Icons.play_arrow : Icons.pause,
                            ),
                            label: Text(viewModel.isPaused ? 'Продолжить' : 'Пауза'),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: FilledButton.icon(
                            onPressed: () {
                              final prepared = viewModel.finishAndPrepare();
                              if (prepared != null) {
                                onRidePrepared(prepared);
                              }
                            },
                            icon: const Icon(Icons.stop),
                            label: const Text('Финиш и на карту'),
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _TelemetryTile extends StatelessWidget {
  const _TelemetryTile({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final c = context.velasso;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(label, style: TextStyle(fontSize: 12, color: c.mutedInk)),
            const SizedBox(height: 4),
            Text(
              value,
              style: VelassoTheme.tabularMetricStyle.copyWith(
                fontSize: 18,
                color: c.ink,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
