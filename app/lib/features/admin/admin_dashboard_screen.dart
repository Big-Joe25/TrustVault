import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/balance_visibility.dart';
import '../../core/formatters.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_decorations.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/premium_widgets.dart';
import '../../core/widgets/responsive_layout.dart';
import '../../models/admin_models.dart';
import '../../models/profile.dart';
import '../../services/admin_service.dart';
import '../shared/state_widgets.dart';

class AdminDashboardScreen extends StatefulWidget {
  const AdminDashboardScreen({super.key});

  @override
  State<AdminDashboardScreen> createState() => _AdminDashboardScreenState();
}

class _AdminDashboardScreenState extends State<AdminDashboardScreen> {
  AdminMetrics? _metrics;
  List<Profile> _assignedUsers = [];
  bool _loading = true;
  bool _balancesVisible = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadVisibility();
    _load();
  }

  Future<void> _loadVisibility() async {
    final visible = await BalanceVisibility.isVisible();
    if (mounted) setState(() => _balancesVisible = visible);
  }

  Future<void> _toggleBalances() async {
    final next = !_balancesVisible;
    setState(() => _balancesVisible = next);
    await BalanceVisibility.setVisible(next);
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final admin = AdminService(Supabase.instance.client);
      final results = await Future.wait([
        admin.fetchAdminMetrics(),
        admin.fetchAssignedUsers(),
      ]);
      if (mounted) {
        setState(() {
          _metrics = results[0] as AdminMetrics;
          _assignedUsers = results[1] as List<Profile>;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = 'Failed to load admin dashboard');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final metrics = _metrics;

    return SingleChildScrollView(
      padding: context.adminPagePadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ResponsivePageHeader(
            title: 'Admin Dashboard',
            subtitle: 'Assigned-user oversight queues and account activity',
            actions: [
              IconButton.filledTonal(
                onPressed: _toggleBalances,
                icon: Icon(
                  _balancesVisible
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                ),
                tooltip: _balancesVisible ? 'Hide balances' : 'Show balances',
              ),
              IconButton.filledTonal(
                onPressed: _load,
                icon: const Icon(Icons.refresh_rounded),
                tooltip: 'Refresh metrics',
              ),
            ],
          ),
          const SizedBox(height: 28),
          if (_loading && metrics == null)
            const Center(
                child:
                    CircularProgressIndicator(color: AppColors.secondaryBlue))
          else if (_error != null)
            ErrorBanner(message: _error!)
          else if (metrics != null) ...[
            ResponsiveMetricGrid(
              children: [
                _MetricCard(
                  title: 'Assigned users',
                  value: '${metrics.totalUsers}',
                  icon: Icons.people_outline_rounded,
                ),
                _MetricCard(
                  title: 'Pending KYC',
                  value: '${metrics.pendingKyc}',
                  icon: Icons.how_to_reg_outlined,
                  highlight: metrics.pendingKyc > 0,
                  onTap: () => context.go('/admin/kyc'),
                ),
                _MetricCard(
                  title: 'Pending funding',
                  value: '${metrics.pendingFunding}',
                  icon: Icons.pending_actions_outlined,
                  highlight: metrics.pendingFunding > 0,
                  onTap: () => context.go('/admin/funding'),
                ),
                _MetricCard(
                  title: 'Pending withdrawals',
                  value: '${metrics.pendingWithdrawals}',
                  icon: Icons.outbound_outlined,
                  highlight: metrics.pendingWithdrawals > 0,
                  onTap: () => context.go('/admin/withdrawals'),
                ),
                _MetricCard(
                  title: 'Open flags',
                  value: '${metrics.openFlags}',
                  icon: Icons.flag_outlined,
                  highlight: metrics.openFlags > 0,
                  onTap: () => context.go('/admin/flags'),
                ),
                _MetricCard(
                  title: '24h volume',
                  value: BalanceVisibility.maskOrFormat(
                    _balancesVisible,
                    formatNaira(metrics.dailyVolume),
                  ),
                  icon: Icons.show_chart_rounded,
                ),
              ],
            ),
            const SizedBox(height: 36),
            const SectionHeader(title: 'Quick Queues'),
            const SizedBox(height: 16),
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _QueueCard(
                  title: 'KYC Submissions',
                  count: metrics.pendingKyc,
                  description: 'Identity verification queue awaiting review',
                  buttonLabel: 'Go to KYC Queue',
                  onPressed: () => context.go('/admin/kyc'),
                ),
                const SizedBox(height: 16),
                _QueueCard(
                  title: 'Funding Requests',
                  count: metrics.pendingFunding,
                  description:
                      'User balance funding requests awaiting approval',
                  buttonLabel: 'Go to Funding Queue',
                  onPressed: () => context.go('/admin/funding'),
                ),
                const SizedBox(height: 16),
                _QueueCard(
                  title: 'Withdrawal Requests',
                  count: metrics.pendingWithdrawals,
                  description:
                      'Pending withdrawals awaiting release or decline',
                  buttonLabel: 'Go to Withdrawals Queue',
                  onPressed: () => context.go('/admin/withdrawals'),
                ),
              ],
            ),
            const SizedBox(height: 36),
            const SectionHeader(title: 'Assigned Users'),
            const SizedBox(height: 16),
            _AssignedUsersCard(users: _assignedUsers),
          ],
        ],
      ),
    );
  }
}

class _AssignedUsersCard extends StatelessWidget {
  const _AssignedUsersCard({required this.users});

  final List<Profile> users;

  @override
  Widget build(BuildContext context) {
    if (users.isEmpty) {
      return const PremiumCard(
        child: EmptyState(
          icon: Icons.person_off_outlined,
          title: 'No users assigned',
          message:
              'A super admin must assign users before their records and queues appear here.',
        ),
      );
    }

    final visibleUsers = users.take(6).toList();

    return PremiumCard(
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          for (var index = 0; index < visibleUsers.length; index++) ...[
            _AssignedUserRow(profile: visibleUsers[index]),
            if (index < visibleUsers.length - 1)
              Divider(
                height: 1,
                color: AppColors.borderGrey.withValues(alpha: 0.6),
              ),
          ],
          if (users.length > visibleUsers.length) ...[
            Divider(
              height: 1,
              color: AppColors.borderGrey.withValues(alpha: 0.6),
            ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                '${users.length - visibleUsers.length} more assigned user(s)',
                style: AppTypography.textTheme.bodySmall,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _AssignedUserRow extends StatelessWidget {
  const _AssignedUserRow({required this.profile});

  final Profile profile;

  @override
  Widget build(BuildContext context) {
    final name = profile.fullName.isEmpty ? 'Unnamed User' : profile.fullName;
    final details = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(name,
            style: AppTypography.textTheme.bodyMedium
                ?.copyWith(fontWeight: FontWeight.w600)),
        Text(profile.email, style: AppTypography.textTheme.bodySmall),
      ],
    );
    final statuses = Wrap(
      spacing: 8,
      runSpacing: 6,
      children: [
        StatusPill(
          label: profile.accountStatus.label,
          color: profile.accountStatus == AccountStatus.frozen
              ? AppColors.error
              : AppColors.secondaryBlue,
        ),
        StatusPill(
          label: 'KYC ${profile.kycStatus.value.replaceAll('_', ' ')}',
          color: profile.kycStatus == KycStatus.approved
              ? AppColors.success
              : AppColors.accentGold,
        ),
      ],
    );

    return Padding(
      padding: const EdgeInsets.all(16),
      child: context.isCompact
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                details,
                const SizedBox(height: 10),
                statuses,
              ],
            )
          : Row(
              children: [
                CircleAvatar(
                  backgroundColor:
                      AppColors.secondaryBlue.withValues(alpha: 0.12),
                  child: const Icon(Icons.person_outline,
                      color: AppColors.secondaryBlue),
                ),
                const SizedBox(width: 12),
                Expanded(child: details),
                statuses,
              ],
            ),
    );
  }
}

class _MetricCard extends StatelessWidget {
  const _MetricCard({
    required this.title,
    required this.value,
    required this.icon,
    this.highlight = false,
    this.onTap,
  });

  final String title;
  final String value;
  final IconData icon;
  final bool highlight;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppDecorations.radiusMd),
        child: PremiumCard(
          padding: EdgeInsets.all(context.isMobile ? 16 : 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: (highlight
                              ? AppColors.secondaryBlue
                              : AppColors.textMuted)
                          .withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(
                      icon,
                      size: 20,
                      color: highlight
                          ? AppColors.secondaryBlue
                          : AppColors.textMuted,
                    ),
                  ),
                  const Spacer(),
                  if (highlight)
                    Container(
                      width: 8,
                      height: 8,
                      decoration: const BoxDecoration(
                        color: AppColors.secondaryBlue,
                        shape: BoxShape.circle,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 16),
              Text(
                value,
                style: AppTypography.textTheme.headlineMedium?.copyWith(
                  fontSize: context.isMobile ? 22 : null,
                ),
              ),
              const SizedBox(height: 4),
              Text(title, style: AppTypography.textTheme.bodySmall),
            ],
          ),
        ),
      ),
    );
  }
}

class _QueueCard extends StatelessWidget {
  const _QueueCard({
    required this.title,
    required this.count,
    required this.description,
    required this.buttonLabel,
    required this.onPressed,
  });

  final String title;
  final int count;
  final String description;
  final String buttonLabel;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return PremiumCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(title, style: AppTypography.textTheme.titleMedium),
              const Spacer(),
              StatusPill(
                label: '$count pending',
                color: count > 0 ? AppColors.accentGold : AppColors.textMuted,
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(description, style: AppTypography.textTheme.bodySmall),
          const SizedBox(height: 20),
          FilledButton(onPressed: onPressed, child: Text(buttonLabel)),
        ],
      ),
    );
  }
}
