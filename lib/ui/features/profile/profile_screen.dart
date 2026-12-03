import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:velasso/core/utils/formatters.dart';
import 'package:velasso/domain/models/territory_models.dart';
import 'package:velasso/ui/core/velasso_theme.dart';
import 'package:velasso/ui/features/profile/profile_view_model.dart';

class ProfileScreen extends StatefulWidget {
  const ProfileScreen({
    super.key,
    required this.viewModel,
    this.onInspectRider,
  });

  final ProfileViewModel viewModel;
  final ValueChanged<String>? onInspectRider;

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  final _editNameCtrl = TextEditingController();
  final _clubNameCtrl = TextEditingController();
  final _inviteCtrl = TextEditingController();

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
    super.dispose();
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
              constraints: const BoxConstraints(maxWidth: 720),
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
                      Text(
                        p.displayName,
                        style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: c.ink),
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
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    'Территория: ${formatArea(p.totalAreaM2)}',
                    style: VelassoTheme.tabularMetricStyle.copyWith(color: c.emerald, fontSize: 15),
                  ),
                ),
                Text(
                  'Пробег: ${formatDistance(p.totalDistanceM)}',
                  style: VelassoTheme.tabularMetricStyle.copyWith(color: c.ink, fontSize: 15),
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

  Widget _buildLeaderboardCard(ProfileViewModel vm, VelassoColors c) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              'Рейтинг территорий',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: c.ink),
            ),
            const SizedBox(height: 10),
            if (vm.leaderboard.isEmpty)
              Text(
                'Пока нет захваченных территорий. Будьте первым!',
                style: TextStyle(fontSize: 13, color: c.mutedInk),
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
                        if (widget.onInspectRider != null) ...<Widget>[
                          const SizedBox(width: 4),
                          Icon(Icons.chevron_right, size: 18, color: c.mutedInk),
                        ],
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
