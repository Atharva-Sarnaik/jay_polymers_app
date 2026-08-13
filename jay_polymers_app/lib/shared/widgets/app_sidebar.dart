import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';
import 'sync_indicator.dart';

class AppNavItem {
  final String path;
  final IconData icon;
  final IconData selectedIcon;
  final String label;
  const AppNavItem(this.path, this.icon, this.selectedIcon, this.label);
}

class AppSidebar extends StatelessWidget {
  final List<AppNavItem> navItems;
  final int selectedIndex;
  final ValueChanged<int> onTap;
  final VoidCallback onSignOut;
  final String roleLabel;
  final Widget? extraTopWidget;

  const AppSidebar({
    super.key,
    required this.navItems,
    required this.selectedIndex,
    required this.onTap,
    required this.onSignOut,
    required this.roleLabel,
    this.extraTopWidget,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 220,
      color: AppTheme.surfaceElevated,
      child: Column(
        children: [
          const SizedBox(height: 24),
          // Logo
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(children: [
              Container(
                width: 40, height: 40,
                decoration: BoxDecoration(
                  color: AppTheme.accentPrimary,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(Icons.plumbing_rounded, size: 22, color: AppTheme.accentText),
              ),
              const SizedBox(width: 12),
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('Jay Polymers', style: TextStyle(color: AppTheme.textPrimary, fontWeight: FontWeight.w600, fontSize: 14)),
                Text(roleLabel, style: const TextStyle(color: AppTheme.textSecondary, fontSize: 11)),
              ]),
            ]),
          ),
          const SizedBox(height: 8),
          if (extraTopWidget != null) extraTopWidget!,
          const SizedBox(height: 16),
          const Divider(height: 1),
          const SizedBox(height: 8),
          ...navItems.asMap().entries.map((e) {
            final selected = e.key == selectedIndex;
            return _SidebarTile(
              icon: selected ? e.value.selectedIcon : e.value.icon,
              label: e.value.label,
              selected: selected,
              onTap: () => onTap(e.key),
            );
          }),
          const Spacer(),
          const Divider(height: 1),
          _SidebarTile(
            icon: Icons.logout,
            label: 'Sign Out',
            selected: false,
            onTap: onSignOut,
          ),
          const SizedBox(height: 8),
        ],
      ),
    );
  }
}

class _SidebarTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _SidebarTile({required this.icon, required this.label, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      child: ListTile(
        leading: Icon(icon, color: selected ? AppTheme.accentPrimary : AppTheme.textSecondary, size: 22),
        title: Text(label, style: TextStyle(
          color: selected ? AppTheme.accentPrimary : AppTheme.textSecondary,
          fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
          fontSize: 14,
        )),
        selected: selected,
        selectedTileColor: AppTheme.accentPrimary.withValues(alpha: 0.1),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        dense: true,
        onTap: onTap,
      ),
    );
  }
}
