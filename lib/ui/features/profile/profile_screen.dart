import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:velasso/core/utils/formatters.dart';
import 'package:velasso/domain/models/territory_models.dart';
import 'package:velasso/domain/use_cases/bike_anti_cheat.dart';
import 'package:velasso/ui/core/velasso_theme.dart';
import 'package:velasso/ui/features/profile/profile_view_model.dart';

typedef InspectRiderCallback = void Function(String userId, {String? rideId});

enum _TournamentSortColumn {
  points(2),
  radius(3),
  area(4),
  distance(5);

  const _TournamentSortColumn(this.columnIndex);
  final int columnIndex;
}

enum _AdminRideFilter {
  all('Все'),
  pendingReview('На проверке'),
  closed('С захватом'),
  open('Незамкнутые'),
  archived('Архив');

  const _AdminRideFilter(this.label);
  final String label;
}

class ProfileScreen extends StatefulWidget {
  const ProfileScreen({
    super.key,
    required this.viewModel,
    this.onInspectRider,
  });

  final ProfileViewModel viewModel;
  final InspectRiderCallback? onInspectRider;

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  final _editNameCtrl = TextEditingController();
  final _clubNameCtrl = TextEditingController();
  final _inviteCtrl = TextEditingController();
  final _qaEmailCtrl = TextEditingController();
  final _qaPassCtrl = TextEditingController();
  final _onelapAccountCtrl = TextEditingController();
  final _onelapPasswordCtrl = TextEditingController();
  final _dodofoEmailCtrl = TextEditingController();
  final _dodofoPasswordCtrl = TextEditingController();
  final _dodofoCaptchaCtrl = TextEditingController();
  bool _showQaLogin = false;

  _TournamentSortColumn _sortColumn = _TournamentSortColumn.points;
  bool _sortAscending = false;
  _AdminRideFilter _adminFilter = _AdminRideFilter.all;

  @override
  void initState() {
    super.initState();
    widget.viewModel.loadAll();
  }

  @override
  void dispose() {
    _editNameCtrl.dispose();
    _clubNameCtrl.dispose();
    _inviteCtrl.dispose();
    _qaEmailCtrl.dispose();
    _qaPassCtrl.dispose();
    _onelapAccountCtrl.dispose();
    _onelapPasswordCtrl.dispose();
    _dodofoEmailCtrl.dispose();
    _dodofoPasswordCtrl.dispose();
    _dodofoCaptchaCtrl.dispose();
    super.dispose();
  }

  String _formatSyncTime(DateTime dt) {
    final dd = dt.day.toString().padLeft(2, '0');
    final mm = dt.month.toString().padLeft(2, '0');
    final hh = dt.hour.toString().padLeft(2, '0');
    final min = dt.minute.toString().padLeft(2, '0');
    return '$dd.$mm · $hh:$min';
  }

  Future<void> _confirmDisconnectProvider(
    BuildContext context, {
    required String providerName,
    required Future<void> Function() onDisconnect,
  }) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Отключить $providerName?'),
        content: const Text(
          'Автосинхронизация новых заездов остановится, а сессия будет удалена. Уже загруженные в Velasso треки и территории сохранятся.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Отключить'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await onDisconnect();
    }
  }

  Color _parseColor(String hex) {
    final clean = hex.replaceFirst('#', '');
    return Color(0xFF000000 | (int.tryParse(clean, radix: 16) ?? 0x059669));
  }

  Future<void> _copyInviteCode(BuildContext context, ClubSummary club) async {
    await Clipboard.setData(ClipboardData(text: club.inviteCode));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Код клуба «${club.name}» скопирован: ${club.inviteCode}'),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.velasso;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Профиль, клубы и рейтинг'),
        actions: <Widget>[
          IconButton(
            tooltip: 'Обновить',
            onPressed: widget.viewModel.loadAll,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: widget.viewModel,
        builder: (context, _) {
          final vm = widget.viewModel;
          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 920),
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: <Widget>[
                  if (vm.errorMessage != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Card(
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Text(
                            vm.errorMessage!,
                            style: TextStyle(color: c.heartCoral),
                          ),
                        ),
                      ),
                    ),
                  if (vm.infoMessage != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Card(
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Text(
                            vm.infoMessage!,
                            style: TextStyle(color: c.emerald, fontWeight: FontWeight.w600),
                          ),
                        ),
                      ),
                    ),
                  if (!vm.isAuthenticated)
                    _buildAuthCard(vm, c)
                  else if (vm.profile != null) ...<Widget>[
                    _buildProfileCard(vm, c),
                    const SizedBox(height: 14),
                    _buildOnelapCard(vm, c),
                    const SizedBox(height: 14),
                    _buildDodofoCard(vm, c),
                    if (vm.profile!.isAdmin) ...<Widget>[
                      const SizedBox(height: 14),
                      _buildAdminCard(vm, c),
                    ],
                    const SizedBox(height: 14),
                    _buildClubCard(vm, c),
                  ],
                  const SizedBox(height: 14),
                  _buildLeaderboardCard(vm, c),
                  const SizedBox(height: 14),
                  _buildBattlesCard(vm, c),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildAuthCard(ProfileViewModel vm, VelassoColors c) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(
              'Вход в Velasso',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: c.ink),
            ),
            const SizedBox(height: 6),
            Text(
              vm.isCloudConfigured
                  ? 'Вход через Telegram-бота @velasso_login_bot: один аккаунт синхронизирует заезды, цвет кварталов и клуб между сайтом и Android и защищает рейтинг от мультиаккаунтов.'
                  : 'Для входа запустите приложение с ключами Supabase из .env.local.',
              style: TextStyle(fontSize: 13, color: c.mutedInk),
            ),
            const SizedBox(height: 14),
            if (vm.isWaitingTelegram) ...<Widget>[
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: c.cyan.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: c.cyan.withValues(alpha: 0.35)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: c.cyan,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Ожидаем подтверждение в Telegram...',
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              color: c.ink,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: <Widget>[
                        FilledButton.icon(
                          onPressed: vm.reopenTelegramBot,
                          icon: const Icon(Icons.send_rounded, size: 16),
                          label: const Text('Открыть бота ещё раз'),
                        ),
                        OutlinedButton(
                          onPressed: vm.cancelTelegramLogin,
                          child: const Text('Отмена'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ] else ...<Widget>[
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFF0284C7),
                  foregroundColor: Colors.white,
                ),
                onPressed: (!vm.isCloudConfigured || vm.isLoading)
                    ? null
                    : vm.startTelegramLogin,
                icon: const Icon(Icons.send_rounded, size: 18),
                label: Text(
                  vm.socialStatus.telegramBotUsername != null
                      ? 'Войти через Telegram (@${vm.socialStatus.telegramBotUsername})'
                      : 'Войти через Telegram',
                ),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => setState(() => _showQaLogin = !_showQaLogin),
                  icon: Icon(
                    _showQaLogin ? Icons.expand_less : Icons.key_outlined,
                    size: 16,
                  ),
                  label: const Text(
                    'Технический вход (QA / Email)',
                    style: TextStyle(fontSize: 12),
                  ),
                ),
              ),
              if (_showQaLogin) ...<Widget>[
                const SizedBox(height: 8),
                TextField(
                  controller: _qaEmailCtrl,
                  keyboardType: TextInputType.emailAddress,
                  decoration: const InputDecoration(
                    labelText: 'Email',
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _qaPassCtrl,
                  obscureText: true,
                  decoration: const InputDecoration(
                    labelText: 'Пароль',
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: (!vm.isCloudConfigured || vm.isLoading)
                      ? null
                      : () => vm.signIn(
                            email: _qaEmailCtrl.text,
                            password: _qaPassCtrl.text,
                          ),
                  icon: const Icon(Icons.login, size: 17),
                  label: const Text('Войти по логину QA'),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildProfileCard(ProfileViewModel vm, VelassoColors c) {
    final p = vm.profile!;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                CircleAvatar(
                  backgroundColor: _parseColor(p.colorHex),
                  foregroundColor: Colors.white,
                  child: Text(p.displayName.isNotEmpty ? p.displayName[0].toUpperCase() : 'V'),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          Flexible(
                            child: Text(
                              p.displayName,
                              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: c.ink),
                            ),
                          ),
                          if (p.isAdmin) ...<Widget>[
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                              decoration: BoxDecoration(
                                color: c.rivalPurple.withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                'АДМИН',
                                style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w800,
                                  color: c.rivalPurple,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      Text(
                        '@${p.username}${p.clubName != null ? " · Клуб «${p.clubName}»" : ""}',
                        style: TextStyle(fontSize: 13, color: c.mutedInk),
                      ),
                      if (vm.currentUserEmail != null)
                        Text(
                          vm.currentUserEmail!,
                          style: TextStyle(fontSize: 12, color: c.mutedInk),
                        ),
                    ],
                  ),
                ),
                OutlinedButton(
                  onPressed: vm.signOut,
                  child: const Text('Выйти'),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 16,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                Text(
                  'Территория: ${formatArea(p.totalAreaM2)}',
                  style: VelassoTheme.tabularMetricStyle.copyWith(color: c.emerald, fontSize: 15),
                ),
                Text(
                  'Очки сезона: ${p.seasonPoints}',
                  style: VelassoTheme.tabularMetricStyle.copyWith(color: c.cyan, fontSize: 15),
                ),
                Text(
                  'Макс. радиус: ${p.maxRadiusKm.toStringAsFixed(1)} км',
                  style: VelassoTheme.tabularMetricStyle.copyWith(color: c.ink, fontSize: 14),
                ),
                Text(
                  'Пробег: ${formatDistance(p.totalDistanceM)}',
                  style: VelassoTheme.tabularMetricStyle.copyWith(color: c.ink, fontSize: 14),
                ),
                if (widget.onInspectRider != null)
                  OutlinedButton.icon(
                    onPressed: () => widget.onInspectRider!(p.id),
                    icon: Icon(Icons.route_outlined, size: 16, color: c.cyan),
                    label: const Text('Мои маршруты на карте'),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: <Widget>[
                Expanded(
                  child: TextField(
                    controller: _editNameCtrl,
                    decoration: InputDecoration(
                      labelText: 'Имя в рейтинге (сейчас: ${p.displayName})',
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                OutlinedButton(
                  onPressed: vm.isLoading
                      ? null
                      : () async {
                          await vm.updateDisplayName(_editNameCtrl.text);
                          _editNameCtrl.clear();
                        },
                  child: const Text('Сохранить'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text('Цвет ваших кварталов на карте:', style: TextStyle(fontSize: 13, color: c.mutedInk)),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: ProfileViewModel.availableColors.map((hex) {
                final selected = p.colorHex.toUpperCase() == hex.toUpperCase();
                return InkWell(
                  borderRadius: BorderRadius.circular(20),
                  onTap: () => vm.updateColor(hex),
                  child: Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      color: _parseColor(hex),
                      shape: BoxShape.circle,
                      border: selected ? Border.all(color: c.ink, width: 3) : null,
                    ),
                  ),
                );
              }).toList(growable: false),
            ),
            const SizedBox(height: 12),
            Container(
              decoration: BoxDecoration(
                color: c.canvas,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: c.border),
              ),
              child: SwitchListTile(
                value: p.isPublicProfile,
                onChanged: vm.isLoading ? null : vm.updatePrivacy,
                dense: true,
                title: const Text(
                  'Открытый профиль (маршруты видны всем)',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                ),
                subtitle: Text(
                  p.isPublicProfile
                      ? 'Маршруты видны соперникам с автоматической обрезкой 200 м от старта/финиша у дома.'
                      : 'По умолчанию закрыт: другие игроки видят только ваше имя, цвет и площадь зоны.',
                  style: TextStyle(fontSize: 11, color: c.mutedInk),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildOnelapCard(ProfileViewModel vm, VelassoColors c) {
    final status = vm.onelapStatus;
    final needsReauth = status.needsReauth;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              alignment: WrapAlignment.spaceBetween,
              children: <Widget>[
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(Icons.sync_rounded, size: 19, color: c.cyan),
                    const SizedBox(width: 8),
                    Text(
                      'Синхронизация OnelapFit',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: c.ink,
                      ),
                    ),
                  ],
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: (status.connected
                            ? (needsReauth ? c.heartCoral : c.emerald)
                            : c.cyan)
                        .withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    status.connected
                        ? (needsReauth ? 'Нужен повторный вход' : 'Подключено')
                        : 'Geoid / Magene',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: status.connected
                          ? (needsReauth ? c.heartCoral : c.emerald)
                          : c.cyan,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (!status.connected) ...<Widget>[
              Text(
                'Подключите международный аккаунт OnelapFit (onelap.com): оригинальные .FIT-треки с велокомпа за последние 14 дней будут подтягиваться автоматически при открытии Velasso и проходить проверку Smart Arc и античита. Пароль не сохраняется — на сервере хранится только зашифрованный токен.',
                style: TextStyle(fontSize: 12.5, color: c.mutedInk),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _onelapAccountCtrl,
                keyboardType: TextInputType.emailAddress,
                decoration: const InputDecoration(
                  labelText: 'Email / логин OnelapFit',
                  isDense: true,
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _onelapPasswordCtrl,
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: 'Пароль OnelapFit',
                  isDense: true,
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  FilledButton.icon(
                    onPressed: vm.isOnelapBusy
                        ? null
                        : () async {
                            final ok = await vm.connectOnelap(
                              account: _onelapAccountCtrl.text,
                              password: _onelapPasswordCtrl.text,
                            );
                            if (ok) {
                              _onelapPasswordCtrl.clear();
                            }
                          },
                    icon: const Icon(Icons.link_rounded, size: 18),
                    label: Text(
                      vm.isOnelapBusy
                          ? 'Подключаем...'
                          : 'Подключить OnelapFit',
                    ),
                  ),
                ],
              ),
            ] else ...<Widget>[
              Wrap(
                spacing: 16,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  Text(
                    'Аккаунт: ${status.accountLabel ?? 'OnelapFit'}',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: c.ink,
                    ),
                  ),
                  Text(
                    'Импортировано ключей: ${status.syncedCount}',
                    style: VelassoTheme.tabularMetricStyle.copyWith(
                      fontSize: 13,
                      color: c.emerald,
                    ),
                  ),
                  if (status.lastSyncAt != null)
                    Text(
                      'Последний синк: ${_formatSyncTime(status.lastSyncAt!)}',
                      style: VelassoTheme.tabularMetricStyle.copyWith(
                        fontSize: 12.5,
                        color: c.mutedInk,
                      ),
                    ),
                ],
              ),
              if (status.lastSyncError != null &&
                  status.lastSyncError!.isNotEmpty) ...<Widget>[
                const SizedBox(height: 6),
                Text(
                  status.lastSyncError!,
                  style: TextStyle(
                    fontSize: 12,
                    color: needsReauth ? c.heartCoral : c.mutedInk,
                  ),
                ),
              ],
              const SizedBox(height: 10),
              Container(
                decoration: BoxDecoration(
                  color: c.canvas,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: c.border),
                ),
                child: SwitchListTile(
                  value: status.autoSyncEnabled,
                  onChanged: vm.isOnelapBusy ? null : vm.setOnelapAutoSync,
                  dense: true,
                  title: const Text(
                    'Автосинхронизация при открытии Velasso',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                  ),
                  subtitle: Text(
                    'Проверяет новые .FIT за последние 14 дней при старте приложения.',
                    style: TextStyle(fontSize: 11, color: c.mutedInk),
                  ),
                ),
              ),
              if (vm.isOnelapBusy) ...<Widget>[
                const SizedBox(height: 10),
                LinearProgressIndicator(
                  value: vm.onelapSyncTotal > 0
                      ? vm.onelapSyncDone / vm.onelapSyncTotal
                      : null,
                ),
                const SizedBox(height: 4),
                Text(
                  vm.onelapSyncTotal > 0
                      ? 'Синхронизируем треки: ${vm.onelapSyncDone} из ${vm.onelapSyncTotal}...'
                      : 'Проверяем новые заезды в OnelapFit...',
                  style: VelassoTheme.tabularMetricStyle.copyWith(
                    fontSize: 12,
                    color: c.mutedInk,
                  ),
                ),
              ],
              if (needsReauth) ...<Widget>[
                const SizedBox(height: 10),
                TextField(
                  controller: _onelapPasswordCtrl,
                  obscureText: true,
                  decoration: const InputDecoration(
                    labelText: 'Пароль OnelapFit для обновления сессии',
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 8),
              ] else
                const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  if (needsReauth)
                    FilledButton.icon(
                      onPressed: vm.isOnelapBusy
                          ? null
                          : () async {
                              final account = _onelapAccountCtrl.text.trim().isNotEmpty
                                  ? _onelapAccountCtrl.text.trim()
                                  : (status.accountLabel ?? '');
                              final ok = await vm.connectOnelap(
                                account: account,
                                password: _onelapPasswordCtrl.text,
                              );
                              if (ok) {
                                _onelapPasswordCtrl.clear();
                              }
                            },
                      icon: const Icon(Icons.refresh_rounded, size: 17),
                      label: const Text('Обновить вход'),
                    )
                  else
                    FilledButton.icon(
                      onPressed: vm.isOnelapBusy
                          ? null
                          : () => vm.syncOnelapNow(silent: false),
                      icon: const Icon(Icons.sync_rounded, size: 17),
                      label: const Text('Синхронизировать сейчас'),
                    ),
                  OutlinedButton.icon(
                    onPressed: vm.isOnelapBusy
                        ? null
                        : () => _confirmDisconnectProvider(
                              context,
                              providerName: 'OnelapFit',
                              onDisconnect: vm.disconnectOnelap,
                            ),
                    icon: const Icon(Icons.link_off_rounded, size: 17),
                    label: const Text('Отключить'),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildDodofoCard(ProfileViewModel vm, VelassoColors c) {
    final status = vm.dodofoStatus;
    final needsReauth = status.needsReauth;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              alignment: WrapAlignment.spaceBetween,
              children: <Widget>[
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(Icons.directions_bike_rounded, size: 19, color: c.emerald),
                    const SizedBox(width: 8),
                    Text(
                      'Синхронизация Dodofo',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: c.ink,
                      ),
                    ),
                  ],
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: (status.connected
                            ? (needsReauth ? c.heartCoral : c.emerald)
                            : c.emerald)
                        .withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    status.connected
                        ? (needsReauth ? 'Нужен повторный вход' : 'Подключено')
                        : 'dodofo.ru',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: status.connected
                          ? (needsReauth ? c.heartCoral : c.emerald)
                          : c.emerald,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (!status.connected) ...<Widget>[
              Text(
                'Подключите аккаунт dodofo.ru: велотренировки (.FIT / .GPX) за последние 14 дней будут автоматически подтягиваться при открытии Velasso. Пароль не сохраняется — на сервере хранятся только зашифрованные cookies сессии. (Если входите в Dodofo через VK или Яндекс ID, сначала задайте пароль в настройках профиля dodofo.ru.)',
                style: TextStyle(fontSize: 12.5, color: c.mutedInk),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _dodofoEmailCtrl,
                keyboardType: TextInputType.emailAddress,
                decoration: const InputDecoration(
                  labelText: 'Email Dodofo',
                  isDense: true,
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _dodofoPasswordCtrl,
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: 'Пароль Dodofo',
                  isDense: true,
                ),
              ),
              if (vm.dodofoCaptchaQuestion != null) ...<Widget>[
                const SizedBox(height: 8),
                TextField(
                  controller: _dodofoCaptchaCtrl,
                  decoration: InputDecoration(
                    labelText: 'Проверка Dodofo: ${vm.dodofoCaptchaQuestion}',
                    hintText: 'Введите ответ',
                    isDense: true,
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  FilledButton.icon(
                    onPressed: vm.isDodofoBusy
                        ? null
                        : () async {
                            final ok = await vm.connectDodofo(
                              email: _dodofoEmailCtrl.text,
                              password: _dodofoPasswordCtrl.text,
                              captchaAnswer: _dodofoCaptchaCtrl.text,
                            );
                            if (ok) {
                              _dodofoPasswordCtrl.clear();
                              _dodofoCaptchaCtrl.clear();
                            }
                          },
                    icon: const Icon(Icons.link_rounded, size: 18),
                    label: Text(
                      vm.isDodofoBusy ? 'Подключаем...' : 'Подключить Dodofo',
                    ),
                  ),
                ],
              ),
            ] else ...<Widget>[
              Wrap(
                spacing: 16,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  Text(
                    'Аккаунт: ${status.accountLabel ?? 'Dodofo'}',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: c.ink,
                    ),
                  ),
                  Text(
                    'Синхронизировано: ${status.syncedCount}',
                    style: VelassoTheme.tabularMetricStyle.copyWith(
                      fontSize: 13,
                      color: c.emerald,
                    ),
                  ),
                  if (status.lastSyncAt != null)
                    Text(
                      'Последний синк: ${_formatSyncTime(status.lastSyncAt!)}',
                      style: VelassoTheme.tabularMetricStyle.copyWith(
                        fontSize: 12.5,
                        color: c.mutedInk,
                      ),
                    ),
                ],
              ),
              if (status.lastSyncError != null &&
                  status.lastSyncError!.isNotEmpty) ...<Widget>[
                const SizedBox(height: 6),
                Text(
                  status.lastSyncError!,
                  style: TextStyle(
                    fontSize: 12,
                    color: needsReauth ? c.heartCoral : c.mutedInk,
                  ),
                ),
              ],
              const SizedBox(height: 10),
              Container(
                decoration: BoxDecoration(
                  color: c.canvas,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: c.border),
                ),
                child: SwitchListTile(
                  value: status.autoSyncEnabled,
                  onChanged: vm.isDodofoBusy ? null : vm.setDodofoAutoSync,
                  dense: true,
                  title: const Text(
                    'Автосинхронизация при открытии Velasso',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                  ),
                  subtitle: Text(
                    'Проверяет велотренировки за последние 14 дней при старте приложения.',
                    style: TextStyle(fontSize: 11, color: c.mutedInk),
                  ),
                ),
              ),
              if (vm.isDodofoBusy) ...<Widget>[
                const SizedBox(height: 10),
                LinearProgressIndicator(
                  value: vm.dodofoSyncTotal > 0
                      ? vm.dodofoSyncDone / vm.dodofoSyncTotal
                      : null,
                ),
                const SizedBox(height: 4),
                Text(
                  vm.dodofoSyncTotal > 0
                      ? 'Синхронизируем треки Dodofo: ${vm.dodofoSyncDone} из ${vm.dodofoSyncTotal}...'
                      : 'Проверяем новые заезды в Dodofo...',
                  style: VelassoTheme.tabularMetricStyle.copyWith(
                    fontSize: 12,
                    color: c.mutedInk,
                  ),
                ),
              ],
              if (needsReauth) ...<Widget>[
                const SizedBox(height: 10),
                TextField(
                  controller: _dodofoPasswordCtrl,
                  obscureText: true,
                  decoration: const InputDecoration(
                    labelText: 'Пароль Dodofo для обновления сессии',
                    isDense: true,
                  ),
                ),
                if (vm.dodofoCaptchaQuestion != null) ...<Widget>[
                  const SizedBox(height: 8),
                  TextField(
                    controller: _dodofoCaptchaCtrl,
                    decoration: InputDecoration(
                      labelText: 'Проверка Dodofo: ${vm.dodofoCaptchaQuestion}',
                      hintText: 'Введите ответ',
                      isDense: true,
                    ),
                  ),
                ],
                const SizedBox(height: 8),
              ] else
                const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  if (needsReauth)
                    FilledButton.icon(
                      onPressed: vm.isDodofoBusy
                          ? null
                          : () async {
                              final email = _dodofoEmailCtrl.text.trim().isNotEmpty
                                  ? _dodofoEmailCtrl.text.trim()
                                  : (status.accountLabel ?? '');
                              final ok = await vm.connectDodofo(
                                email: email,
                                password: _dodofoPasswordCtrl.text,
                                captchaAnswer: _dodofoCaptchaCtrl.text,
                              );
                              if (ok) {
                                _dodofoPasswordCtrl.clear();
                                _dodofoCaptchaCtrl.clear();
                              }
                            },
                      icon: const Icon(Icons.refresh_rounded, size: 17),
                      label: const Text('Обновить вход'),
                    )
                  else
                    FilledButton.icon(
                      onPressed: vm.isDodofoBusy
                          ? null
                          : () => vm.syncDodofoNow(silent: false),
                      icon: const Icon(Icons.sync_rounded, size: 17),
                      label: const Text('Синхронизировать сейчас'),
                    ),
                  OutlinedButton.icon(
                    onPressed: vm.isDodofoBusy
                        ? null
                        : () => _confirmDisconnectProvider(
                              context,
                              providerName: 'Dodofo',
                              onDisconnect: vm.disconnectDodofo,
                            ),
                    icon: const Icon(Icons.link_off_rounded, size: 17),
                    label: const Text('Отключить'),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildClubCard(ProfileViewModel vm, VelassoColors c) {
    final p = vm.profile!;
    final myClub = vm.clubs.where((cl) => cl.id == p.clubId).firstOrNull;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(
              'Велосообщество (клуб)',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: c.ink),
            ),
            const SizedBox(height: 6),
            Text(
              p.clubName != null
                  ? 'Вы состоите в клубе «${p.clubName}». Ваши кварталы объединяются с одноклубниками на вкладке «Сообщества».'
                  : 'Создайте клуб или введите код приглашения от друга.',
              style: TextStyle(fontSize: 13, color: c.mutedInk),
            ),
            if (myClub != null) ...<Widget>[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: c.emerald.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: c.emerald.withValues(alpha: 0.25)),
                ),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            'Ваш инвайт-код клуба',
                            style: TextStyle(fontSize: 11, color: c.mutedInk),
                          ),
                          SelectableText(
                            myClub.inviteCode,
                            style: VelassoTheme.tabularMetricStyle.copyWith(
                              fontSize: 15,
                              color: c.ink,
                            ),
                          ),
                        ],
                      ),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => _copyInviteCode(context, myClub),
                      icon: const Icon(Icons.copy_rounded, size: 16),
                      label: const Text('Копировать'),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 12),
            Row(
              children: <Widget>[
                Expanded(
                  child: TextField(
                    controller: _clubNameCtrl,
                    decoration: const InputDecoration(labelText: 'Название нового клуба'),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: () => vm.createClub(_clubNameCtrl.text),
                  child: const Text('Создать'),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: <Widget>[
                Expanded(
                  child: TextField(
                    controller: _inviteCtrl,
                    decoration: const InputDecoration(labelText: 'Инвайт-код клуба'),
                  ),
                ),
                const SizedBox(width: 8),
                OutlinedButton(
                  onPressed: () => vm.joinClub(_inviteCtrl.text),
                  child: const Text('Вступить'),
                ),
              ],
            ),
            if (vm.clubs.isNotEmpty) ...<Widget>[
              const SizedBox(height: 12),
              Text('Клубы и коды приглашения:', style: TextStyle(fontSize: 12, color: c.mutedInk)),
              const SizedBox(height: 6),
              ...vm.clubs.take(5).map(
                    (club) => Padding(
                      padding: const EdgeInsets.symmetric(vertical: 3),
                      child: Row(
                        children: <Widget>[
                          Expanded(
                            child: Text(
                              club.name,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: c.ink,
                              ),
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: c.canvas,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: c.border),
                            ),
                            child: SelectableText(
                              club.inviteCode,
                              style: VelassoTheme.tabularMetricStyle.copyWith(
                                fontSize: 12,
                                color: c.ink,
                              ),
                            ),
                          ),
                          IconButton(
                            tooltip: 'Скопировать код',
                            visualDensity: VisualDensity.compact,
                            onPressed: () => _copyInviteCode(context, club),
                            icon: Icon(Icons.copy_rounded, size: 17, color: c.emerald),
                          ),
                        ],
                      ),
                    ),
                  ),
            ],
          ],
        ),
      ),
    );
  }

  List<TournamentEntry> _sortedTournamentEntries(List<TournamentEntry> entries) {
    final copy = List<TournamentEntry>.from(entries);
    copy.sort((a, b) {
      final cmp = switch (_sortColumn) {
        _TournamentSortColumn.points => a.seasonPoints.compareTo(b.seasonPoints),
        _TournamentSortColumn.radius => a.maxRadiusKm.compareTo(b.maxRadiusKm),
        _TournamentSortColumn.area => a.totalAreaM2.compareTo(b.totalAreaM2),
        _TournamentSortColumn.distance => a.totalDistanceM.compareTo(b.totalDistanceM),
      };
      return _sortAscending ? cmp : -cmp;
    });
    return copy;
  }

  void _onSortTournament(_TournamentSortColumn column, bool ascending) {
    setState(() {
      _sortColumn = column;
      _sortAscending = ascending;
    });
  }

  Widget _buildLeaderboardCard(ProfileViewModel vm, VelassoColors c) {
    final season = vm.tournament.season;
    final entries = _sortedTournamentEntries(vm.tournament.entries);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        season?.title ?? 'Турнирная таблица сезона',
                        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: c.ink),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Очки начисляются ежедневно за удержание зон с бонусом за дальний радиус от старта (> 3 км).',
                        style: TextStyle(fontSize: 12, color: c.mutedInk),
                      ),
                    ],
                  ),
                ),
                if (season != null)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: c.emerald.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      '${season.daysLeft} дн.',
                      style: VelassoTheme.tabularMetricStyle.copyWith(
                        fontSize: 12,
                        color: c.emerald,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            if (entries.isEmpty && vm.leaderboard.isEmpty)
              Text(
                'Пока нет замкнутых заездов. Закройте первый круг (старт–финиш ≤ 300 м)!',
                style: TextStyle(fontSize: 13, color: c.mutedInk),
              )
            else if (entries.isNotEmpty)
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: DataTable(
                  headingRowHeight: 38,
                  dataRowMinHeight: 46,
                  dataRowMaxHeight: 54,
                  columnSpacing: 16,
                  horizontalMargin: 8,
                  sortColumnIndex: _sortColumn.columnIndex,
                  sortAscending: _sortAscending,
                  columns: <DataColumn>[
                    const DataColumn(label: Text('#'), numeric: true),
                    const DataColumn(label: Text('Участник')),
                    DataColumn(
                      label: const Text('Очки'),
                      numeric: true,
                      onSort: (_, asc) =>
                          _onSortTournament(_TournamentSortColumn.points, asc),
                    ),
                    DataColumn(
                      label: const Text('Радиус'),
                      numeric: true,
                      onSort: (_, asc) =>
                          _onSortTournament(_TournamentSortColumn.radius, asc),
                    ),
                    DataColumn(
                      label: const Text('Зона'),
                      numeric: true,
                      onSort: (_, asc) =>
                          _onSortTournament(_TournamentSortColumn.area, asc),
                    ),
                    DataColumn(
                      label: const Text('Пробег'),
                      numeric: true,
                      onSort: (_, asc) =>
                          _onSortTournament(_TournamentSortColumn.distance, asc),
                    ),
                  ],
                  rows: entries.map((e) {
                    final canInspect = widget.onInspectRider != null &&
                        (e.isPublicProfile ||
                            e.id == vm.profile?.id ||
                            vm.profile?.isAdmin == true);
                    final metaLine = [
                      if (e.username.isNotEmpty) '@${e.username}',
                      if (e.clubName != null) e.clubName!,
                    ].join(' · ');

                    return DataRow(
                      onSelectChanged: canInspect
                          ? (_) => widget.onInspectRider!(e.id)
                          : null,
                      cells: <DataCell>[
                        DataCell(
                          Text(
                            '#${e.rank}',
                            style: VelassoTheme.tabularMetricStyle.copyWith(color: c.mutedInk),
                          ),
                        ),
                        DataCell(
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Container(
                                width: 10,
                                height: 10,
                                decoration: BoxDecoration(
                                  color: _parseColor(e.colorHex),
                                  shape: BoxShape.circle,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: <Widget>[
                                      Text(
                                        e.displayName,
                                        style: TextStyle(
                                          fontWeight: FontWeight.w700,
                                          color: c.ink,
                                          fontSize: 13,
                                        ),
                                      ),
                                      if (!e.isPublicProfile) ...<Widget>[
                                        const SizedBox(width: 4),
                                        Icon(
                                          Icons.lock_outline,
                                          size: 12,
                                          color: c.mutedInk,
                                        ),
                                      ],
                                    ],
                                  ),
                                  if (metaLine.isNotEmpty)
                                    Text(
                                      metaLine,
                                      style: TextStyle(fontSize: 11, color: c.mutedInk),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        DataCell(
                          Text(
                            '${e.seasonPoints}${e.dailyPoints > 0 ? " (+${e.dailyPoints})" : ""}',
                            style: VelassoTheme.tabularMetricStyle.copyWith(
                              color: c.cyan,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        DataCell(
                          Text(
                            '${e.maxRadiusKm.toStringAsFixed(1)} км',
                            style: VelassoTheme.tabularMetricStyle.copyWith(color: c.ink),
                          ),
                        ),
                        DataCell(
                          Text(
                            formatArea(e.totalAreaM2),
                            style: VelassoTheme.tabularMetricStyle.copyWith(color: c.emerald),
                          ),
                        ),
                        DataCell(
                          Text(
                            formatDistance(e.totalDistanceM),
                            style: VelassoTheme.tabularMetricStyle.copyWith(color: c.mutedInk),
                          ),
                        ),
                      ],
                    );
                  }).toList(growable: false),
                ),
              )
            else
              ...vm.leaderboard.asMap().entries.map((entry) {
                final rank = entry.key + 1;
                final r = entry.value;
                return InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: widget.onInspectRider != null
                      ? () => widget.onInspectRider!(r.id)
                      : null,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
                    child: Row(
                      children: <Widget>[
                        SizedBox(
                          width: 26,
                          child: Text(
                            '#$rank',
                            style: VelassoTheme.tabularMetricStyle.copyWith(color: c.mutedInk),
                          ),
                        ),
                        Container(
                          width: 10,
                          height: 10,
                          decoration: BoxDecoration(
                            color: _parseColor(r.colorHex),
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                r.displayName,
                                style: TextStyle(fontWeight: FontWeight.w600, color: c.ink),
                              ),
                              Text(
                                '@${r.username}',
                                style: TextStyle(fontSize: 11, color: c.mutedInk),
                              ),
                            ],
                          ),
                        ),
                        Text(
                          formatArea(r.totalAreaM2),
                          style: VelassoTheme.tabularMetricStyle.copyWith(color: c.emerald),
                        ),
                      ],
                    ),
                  ),
                );
              }),
          ],
        ),
      ),
    );
  }

  Widget _buildAdminCard(ProfileViewModel vm, VelassoColors c) {
    final data = vm.adminDashboard;
    final filteredRides = (data?.rides ?? const <AdminRideItem>[]).where((r) {
      return switch (_adminFilter) {
        _AdminRideFilter.all => true,
        _AdminRideFilter.pendingReview =>
          !r.isArchived && r.moderationStatus == 'manual_review',
        _AdminRideFilter.closed =>
          !r.isArchived &&
              r.moderationStatus == 'approved' &&
              r.capturedAreaM2 > 0,
        _AdminRideFilter.open => !r.isArchived && r.capturedAreaM2 <= 0,
        _AdminRideFilter.archived => r.isArchived,
      };
    }).toList(growable: false);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Wrap(
              spacing: 12,
              runSpacing: 8,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      'Панель администратора',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: c.ink),
                    ),
                    Text(
                      'Просмотр всех заездов, незамкнутых треков и модерация карты',
                      style: TextStyle(fontSize: 12, color: c.mutedInk),
                    ),
                  ],
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: <Widget>[
                    if ((data?.qaActiveRides ?? 0) > 0)
                      OutlinedButton.icon(
                        onPressed: vm.isModerating
                            ? null
                            : () => vm.moderateRide(action: 'reset_qa_rides'),
                        icon: Icon(Icons.cleaning_services_outlined, size: 16, color: c.heartCoral),
                        label: Text('Очистить QA-заезды (${data!.qaActiveRides})'),
                      ),
                    FilledButton.icon(
                      onPressed: vm.isModerating
                          ? null
                          : () => vm.moderateRide(action: 'recalculate_all'),
                      icon: vm.isModerating
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                            )
                          : const Icon(Icons.sync, size: 16),
                      label: const Text('Пересчитать карту и очки'),
                    ),
                  ],
                ),
              ],
            ),
            if (data != null) ...<Widget>[
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  _AdminStatChip(label: 'Игроков', value: '${data.totalUsers}', color: c.ink),
                  _AdminStatChip(
                    label: 'На проверке',
                    value: '${data.pendingReviewRides}',
                    color: const Color(0xFFD97706),
                  ),
                  _AdminStatChip(label: 'Одобрено с зоной', value: '${data.closedRides}', color: c.emerald),
                  _AdminStatChip(label: 'Незамкнутых', value: '${data.openRides}', color: c.cyan),
                  _AdminStatChip(label: 'Архив', value: '${data.archivedRides}', color: c.mutedInk),
                  _AdminStatChip(label: 'Активных зон', value: '${data.activeTerritories}', color: c.rivalPurple),
                ],
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: _AdminRideFilter.values
                    .map(
                      (f) => ChoiceChip(
                        label: Text(
                          f == _AdminRideFilter.pendingReview &&
                                  data.pendingReviewRides > 0
                              ? 'На проверке (${data.pendingReviewRides})'
                              : f.label,
                        ),
                        selected: _adminFilter == f,
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) => setState(() => _adminFilter = f),
                      ),
                    )
                    .toList(growable: false),
              ),
              const SizedBox(height: 10),
              if (filteredRides.isEmpty)
                Text(
                  'Нет заездов в выбранном фильтре.',
                  style: TextStyle(fontSize: 13, color: c.mutedInk),
                )
              else
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: DataTable(
                    headingRowHeight: 36,
                    dataRowMinHeight: 46,
                    dataRowMaxHeight: 72,
                    columnSpacing: 14,
                    horizontalMargin: 8,
                    columns: const <DataColumn>[
                      DataColumn(label: Text('Участник')),
                      DataColumn(label: Text('Заезд / Античит')),
                      DataColumn(label: Text('Дист.'), numeric: true),
                      DataColumn(label: Text('Разрыв'), numeric: true),
                      DataColumn(label: Text('Зона'), numeric: true),
                      DataColumn(label: Text('Действия')),
                    ],
                    rows: filteredRides.take(50).map((r) {
                      final isOpenGap = r.startFinishGapM > 300;
                      final isPending = !r.isArchived && r.moderationStatus == 'manual_review';
                      final isRejected = !r.isArchived && r.moderationStatus == 'rejected';
                      return DataRow(
                        cells: <DataCell>[
                          DataCell(
                            Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Text(
                                  r.displayName,
                                  style: TextStyle(fontWeight: FontWeight.w600, color: c.ink, fontSize: 12),
                                ),
                                Text(
                                  '@${r.username}',
                                  style: TextStyle(fontSize: 11, color: c.mutedInk),
                                ),
                              ],
                            ),
                          ),
                          DataCell(
                            Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Text(
                                  r.title,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: isPending ? FontWeight.w700 : FontWeight.w500,
                                    color: r.isArchived ? c.mutedInk : c.ink,
                                  ),
                                ),
                                if (r.antiCheatFlags.isNotEmpty || isPending || isRejected)
                                  Text(
                                    '${isPending ? "НА ПРОВЕРКЕ" : (isRejected ? "ОТКЛОНЁН" : "Сигнал")}'
                                    '${r.antiCheatScore > 0 ? " (${r.antiCheatScore})" : ""}'
                                    '${r.antiCheatFlags.isNotEmpty ? ": ${r.antiCheatFlags.take(2).map(describeBikeAntiCheatFlag).join(", ")}" : ""}',
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 10,
                                      fontWeight: FontWeight.w600,
                                      color: isRejected
                                          ? c.heartCoral
                                          : const Color(0xFFD97706),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          DataCell(
                            Text(
                              formatDistance(r.distanceM),
                              style: VelassoTheme.tabularMetricStyle.copyWith(fontSize: 12),
                            ),
                          ),
                          DataCell(
                            Text(
                              '${r.startFinishGapM.round()} м',
                              style: VelassoTheme.tabularMetricStyle.copyWith(
                                fontSize: 12,
                                color: isOpenGap ? c.heartCoral : c.emerald,
                              ),
                            ),
                          ),
                          DataCell(
                            Text(
                              r.capturedAreaM2 > 0 ? formatArea(r.capturedAreaM2) : '—',
                              style: VelassoTheme.tabularMetricStyle.copyWith(
                                fontSize: 12,
                                color: isPending
                                    ? const Color(0xFFD97706)
                                    : (r.capturedAreaM2 > 0 ? c.emerald : c.mutedInk),
                              ),
                            ),
                          ),
                          DataCell(
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                if (!r.isArchived && widget.onInspectRider != null)
                                  IconButton(
                                    tooltip: 'Показать трек на карте',
                                    visualDensity: VisualDensity.compact,
                                    onPressed: () =>
                                        widget.onInspectRider!(r.userId, rideId: r.id),
                                    icon: Icon(Icons.map_outlined, size: 18, color: c.cyan),
                                  ),
                                if (isPending)
                                  IconButton(
                                    tooltip: 'Одобрить захват территории',
                                    visualDensity: VisualDensity.compact,
                                    onPressed: vm.isModerating
                                        ? null
                                        : () => vm.moderateRide(
                                              rideId: r.id,
                                              action: 'approve_ride',
                                            ),
                                    icon: Icon(Icons.verified_outlined, size: 18, color: c.emerald),
                                  ),
                                if (!r.isArchived && (r.capturedAreaM2 > 0 || isPending))
                                  IconButton(
                                    tooltip: 'Отклонить / снять захват зоны',
                                    visualDensity: VisualDensity.compact,
                                    onPressed: vm.isModerating
                                        ? null
                                        : () => vm.moderateRide(
                                              rideId: r.id,
                                              action: 'strip_territory',
                                            ),
                                    icon: Icon(Icons.layers_clear_outlined, size: 18, color: c.rivalPurple),
                                  ),
                                if (!r.isArchived)
                                  IconButton(
                                    tooltip: 'Отправить в архив',
                                    visualDensity: VisualDensity.compact,
                                    onPressed: vm.isModerating
                                        ? null
                                        : () => vm.moderateRide(
                                              rideId: r.id,
                                              action: 'archive',
                                            ),
                                    icon: Icon(Icons.archive_outlined, size: 18, color: c.heartCoral),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      );
                    }).toList(growable: false),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildBattlesCard(ProfileViewModel vm, VelassoColors c) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              'Лента захватов',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: c.ink),
            ),
            const SizedBox(height: 10),
            if (vm.battles.isEmpty)
              Text(
                'Пока перехватов нет: загрузите первую петлю поверх чужого квартала, чтобы открыть боевой журнал.',
                style: TextStyle(fontSize: 13, color: c.mutedInk),
              )
            else
              ...vm.battles.map(
                (b) => Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    children: <Widget>[
                      Container(
                        width: 10,
                        height: 10,
                        decoration: BoxDecoration(
                          color: _parseColor(b.attackerColorHex),
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '${b.attackerName} отрезал у ${b.victimName} (${b.rideTitle})',
                          style: TextStyle(fontSize: 13, color: c.ink),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '+${formatArea(b.stolenAreaM2)}',
                        style: VelassoTheme.tabularMetricStyle.copyWith(
                          color: c.rivalPurple,
                          fontSize: 13,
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

class _AdminStatChip extends StatelessWidget {
  const _AdminStatChip({
    required this.label,
    required this.value,
    required this.color,
  });

  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final c = context.velasso;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            value,
            style: VelassoTheme.tabularMetricStyle.copyWith(
              fontSize: 13,
              fontWeight: FontWeight.w800,
              color: color,
            ),
          ),
          const SizedBox(width: 6),
          Text(
            label,
            style: TextStyle(fontSize: 12, color: c.mutedInk),
          ),
        ],
      ),
    );
  }
}
