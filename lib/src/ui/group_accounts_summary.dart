import 'package:flutter/material.dart';

import '../app_locales.dart';
import '../group_account_member.dart';
import '../group_accounts.dart';
import '../models.dart';
import 'localized_labels.dart';

/// The signed account roles and this device's view of group membership.
/// Device-only members and all actions stay in the separate device list.
class GroupAccountsSummary extends StatelessWidget {
  const GroupAccountsSummary({
    super.key,
    required this.group,
    required this.status,
    required this.activeIds,
  });

  final GroupRecord group;
  final GroupResolution? status;
  final List<String> activeIds;

  @override
  Widget build(BuildContext context) {
    final strings = l10nOf(context);
    final current = status;
    // Never present a different snapshot's status or borrow a contact name.
    if (current == null || !identical(current.group, group)) {
      return Text(strings.groupAccountUnknown);
    }
    final conflicts = current.unverifiedAccountIds.toSet();
    final forks = current.compromisedAccountIds.toSet();
    final remaining = activeIds.toSet();
    final counts = <String, int>{};
    final names = <String, String>{};
    for (final profile in group.memberProfiles.followedBy(
      group.siblingProfiles,
    )) {
      if (!remaining.remove(profile.deviceId)) continue;
      final id = profile.accountId;
      counts[id] = (counts[id] ?? 0) + 1;
      final name = profile.displayName.trim();
      if (name.isNotEmpty) names.putIfAbsent(id, () => name);
    }
    final theme = Theme.of(context);
    final warning = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.error,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          strings.groupAccountsHeading(group.memberAccounts.length),
          style: theme.textTheme.titleSmall,
        ),
        for (final (index, account) in group.memberAccounts.indexed) ...[
          const SizedBox(height: 8),
          Text(
            conflicts.contains(account.accountId) ||
                    forks.contains(account.accountId)
                ? strings.groupAccountIndex(index + 1)
                : names[account.accountId] ??
                      strings.groupAccountIndex(index + 1),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelLarge,
          ),
          Text(
            [
              groupRoleLabel(context, switch (account.role) {
                GroupAccountRole.owner => GroupMemberRole.owner,
                GroupAccountRole.admin => GroupMemberRole.admin,
                GroupAccountRole.moderator => GroupMemberRole.moderator,
                GroupAccountRole.member => GroupMemberRole.member,
              }),
              strings.groupAccountDevices(counts[account.accountId] ?? 0),
            ].join(' · '),
          ),
          if (conflicts.contains(account.accountId))
            Text(strings.groupAccountConflict, style: warning),
          if (forks.contains(account.accountId))
            Text(strings.groupAccountFork, style: warning),
        ],
        if (current.unverifiedDeviceIds.isNotEmpty)
          Text(strings.groupUnverifiedDevices, style: warning),
        if (current.pendingDeviceIds.isNotEmpty)
          Text(strings.groupAwaitingDevices),
        const Divider(height: 24),
      ],
    );
  }
}
