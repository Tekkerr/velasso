import 'package:material_ui/material_ui.dart';
import 'package:velasso/core/utils/formatters.dart';
import 'package:velasso/ui/core/velasso_theme.dart';
import 'package:velasso/ui/features/profile/profile_view_model.dart';

class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key, required this.viewModel});

  final ProfileViewModel viewModel;

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  final _emailCtrl = TextEditingController();
  final _passCtrl = TextEditingController();
  final _nameCtrl = TextEditingController();
  final _editNameCtrl = TextEditingController();
  final _clubNameCtrl = TextEditingController();
  final _inviteCtrl = TextEditingController();
  bool _isSignUpMode = false;

  @override
  void initState() {
    super.initState();
    widget.viewModel.loadAll();
  }

  @override
  void dispose() {
    _emailCtrl.dispose();
    _passCtrl.dispose();
    _nameCtrl.dispose();
    _editNameCtrl.dispose();
    _clubNameCtrl.dispose();
    _inviteCtrl.dispose();
    super.dispose();
  }

  Color _parseColor(String hex) {
    final clean = hex.replaceFirst('#', '');
    return Color(0xFF000000 | (int.tryParse(clean, radix: 16) ?? 0x059669));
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
              _isSignUpMode ? 'Регистрация райдера' : 'Вход в Velasso',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: c.ink),
            ),
            const SizedBox(height: 6),
            Text(
              vm.isCloudConfigured
                  ? 'Единый аккаунт Velasso: вход через Telegram, Яндекс ID, Google или Email синхронизирует заезды, цвет кварталов и клуб между сайтом и Android.'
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
                  backgroundColor: c.cyan,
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
              OutlinedButton.icon(
                onPressed: (!vm.isCloudConfigured || vm.isLoading)
                    ? null
                    : vm.signInWithYandex,
                icon: Container(
                  width: 20,
                  height: 20,
                  alignment: Alignment.center,
                  decoration: const BoxDecoration(
                    color: Color(0xFFFC3F1D),
                    shape: BoxShape.circle,
                  ),
                  child: const Text(
                    'Я',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                label: const Text('Войти через Яндекс ID'),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: (!vm.isCloudConfigured || vm.isLoading)
                    ? null
                    : vm.signInWithGoogle,
                icon: Container(
                  width: 20,
                  height: 20,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: c.surface,
                    shape: BoxShape.circle,
                    border: Border.all(color: c.border),
                  ),
                  child: Text(
                    'G',
                    style: TextStyle(
                      color: c.ink,
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                label: const Text('Войти через Google'),
              ),
            ],
            const SizedBox(height: 14),
            Row(
              children: <Widget>[
                Expanded(child: Divider(color: c.border)),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Text(
                    'или по Email и паролю',
                    style: TextStyle(fontSize: 12, color: c.mutedInk),
                  ),
                ),
                Expanded(child: Divider(color: c.border)),
              ],
            ),
            const SizedBox(height: 12),
            if (_isSignUpMode) ...<Widget>[
              TextField(
                controller: _nameCtrl,
                decoration: const InputDecoration(labelText: 'Имя райдера'),
              ),
              const SizedBox(height: 10),
            ],
            TextField(
              controller: _emailCtrl,
              keyboardType: TextInputType.emailAddress,
              decoration: const InputDecoration(labelText: 'Email'),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _passCtrl,
              obscureText: true,
              decoration: const InputDecoration(labelText: 'Пароль'),
            ),
            const SizedBox(height: 14),
            FilledButton(
              onPressed: (!vm.isCloudConfigured || vm.isLoading)
                  ? null
                  : () {
                      if (_isSignUpMode) {
                        vm.signUp(
                          email: _emailCtrl.text,
                          password: _passCtrl.text,
                          displayName: _nameCtrl.text,
                        );
                      } else {
                        vm.signIn(
                          email: _emailCtrl.text,
                          password: _passCtrl.text,
                        );
                      }
                    },
              child: Text(_isSignUpMode ? 'Создать аккаунт' : 'Войти'),
            ),
            const SizedBox(height: 8),
            TextButton(
              onPressed: () => setState(() => _isSignUpMode = !_isSignUpMode),
              child: Text(
                _isSignUpMode
                    ? 'Уже есть аккаунт? Войти'
                    : 'Нет аккаунта? Зарегистрироваться',
              ),
            ),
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
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Text(
                        '${club.name} (код: ${club.inviteCode})',
                        style: TextStyle(fontSize: 13, color: c.ink),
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
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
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
                        child: Text(
                          r.displayName,
                          style: TextStyle(fontWeight: FontWeight.w600, color: c.ink),
                        ),
                      ),
                      Text(
                        formatArea(r.totalAreaM2),
                        style: VelassoTheme.tabularMetricStyle.copyWith(color: c.emerald),
                      ),
                    ],
                  ),
                );
              }),
          ],
        ),
      ),
    );
  }
}
