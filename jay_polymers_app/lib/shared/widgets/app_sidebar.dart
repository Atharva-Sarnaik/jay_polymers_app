// ─────────────────────────────────────────────────────────────
// app_sidebar.dart — Desktop left-side navigation rail (Windows)
// ─────────────────────────────────────────────────────────────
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
      width: 230,
      decoration: const BoxDecoration(
        color: AppTheme.surfaceElevated,
        border: Border(
          right: BorderSide(color: AppTheme.cardBorder, width: 0.5),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 20),
          // Brand Header
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: AppTheme.accentPrimary,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(
                    Icons.water_drop_rounded,
                    size: 20,
                    color: AppTheme.accentText,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Jay Polymers',
                        style: TextStyle(
                          color: AppTheme.textPrimary,
                          fontWeight: FontWeight.w700,
                          fontSize: 14,
                          letterSpacing: -0.2,
                        ),
                      ),
                      Text(
                        roleLabel.toUpperCase(),
                        style: const TextStyle(
                          color: AppTheme.textMuted,
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 0.5,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          // Sync indicator in sidebar top
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 16),
            child: Align(
              alignment: Alignment.centerLeft,
              child: SyncIndicator(),
            ),
          ),
          const SizedBox(height: 12),
          if (extraTopWidget != null) ...[
            extraTopWidget!,
            const SizedBox(height: 8),
          ],
          const Divider(height: 1, color: AppTheme.cardBorder),
          const SizedBox(height: 12),
          // Navigation Items
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              itemCount: navItems.length,
              itemBuilder: (context, index) {
                final item = navItems[index];
                final selected = index == selectedIndex;
                return _SidebarNavTile(
                  icon: selected ? item.selectedIcon : item.icon,
                  label: item.label,
                  selected: selected,
                  onTap: () => onTap(index),
                );
              },
            ),
          ),
          const Divider(height: 1, color: AppTheme.cardBorder),
          Padding(
            padding: const EdgeInsets.all(10),
            child: _SidebarNavTile(
              icon: Icons.logout_rounded,
              label: 'Sign Out',
              selected: false,
              onTap: onSignOut,
            ),
          ),
          const SizedBox(height: 8),
        ],
      ),
    );
  }
}

class _SidebarNavTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _SidebarNavTile({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Material(
        color: selected ? AppTheme.accentTint : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(10),
          hoverColor: selected ? AppTheme.accentTint : AppTheme.surfaceHover,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                Icon(
                  icon,
                  size: 20,
                  color: selected
                      ? AppTheme.accentPrimary
                      : AppTheme.textSecondary,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    label,
                    style: TextStyle(
                      color: selected
                          ? AppTheme.accentPrimary
                          : AppTheme.textPrimary,
                      fontWeight:
                          selected ? FontWeight.w600 : FontWeight.w500,
                      fontSize: 13,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
