import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';
import '../../core/theme/responsive.dart';
import 'app_sidebar.dart';
import 'sync_indicator.dart';

/// Unified responsive navigation shell:
/// - Desktop (>= 1024px): full 230px left sidebar
/// - Tablet (600–1023px): compact 80px NavigationRail
/// - Mobile (< 600px): bottom NavigationBar (capped at 4 items via More sheet)
class AdaptiveShell extends StatelessWidget {
  final Widget child;
  final List<AppNavItem> navItems;
  final int selectedIndex;
  final String roleLabel;
  final String mobileTitle;
  final ValueChanged<int> onSelectIndex;
  final VoidCallback onSignOut;
  final Widget? extraTopWidget;

  const AdaptiveShell({
    super.key,
    required this.child,
    required this.navItems,
    required this.selectedIndex,
    required this.roleLabel,
    required this.mobileTitle,
    required this.onSelectIndex,
    required this.onSignOut,
    this.extraTopWidget,
  });

  @override
  Widget build(BuildContext context) {
    final screen = Responsive.of(context);

    if (screen == ScreenSize.desktop) {
      return Scaffold(
        backgroundColor: AppTheme.pageBackground,
        body: Row(
          children: [
            AppSidebar(
              navItems: navItems,
              selectedIndex: selectedIndex,
              roleLabel: roleLabel,
              onTap: onSelectIndex,
              onSignOut: onSignOut,
              extraTopWidget: extraTopWidget,
            ),
            Expanded(
              child: ColoredBox(
                color: AppTheme.pageBackground,
                child: child,
              ),
            ),
          ],
        ),
      );
    }

    if (screen == ScreenSize.tablet) {
      return Scaffold(
        backgroundColor: AppTheme.pageBackground,
        body: Row(
          children: [
            Container(
              width: 80,
              decoration: const BoxDecoration(
                color: AppTheme.surfaceElevated,
                border: Border(
                  right: BorderSide(color: AppTheme.cardBorder, width: 0.5),
                ),
              ),
              child: SafeArea(
                child: Column(
                  children: [
                    const SizedBox(height: 12),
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
                    const SizedBox(height: 6),
                    Text(
                      roleLabel.toUpperCase(),
                      style: const TextStyle(
                        color: AppTheme.textMuted,
                        fontSize: 9,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.4,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 8),
                    Expanded(
                      child: LayoutBuilder(
                        builder: (context, constraints) => SingleChildScrollView(
                          child: ConstrainedBox(
                            constraints: BoxConstraints(minHeight: constraints.maxHeight),
                            child: IntrinsicHeight(
                              child: NavigationRail(
                                selectedIndex: selectedIndex.clamp(0, navItems.length - 1),
                                onDestinationSelected: onSelectIndex,
                                backgroundColor: Colors.transparent,
                                indicatorColor: AppTheme.accentTint,
                                labelType: NavigationRailLabelType.all,
                                minWidth: 76,
                                selectedIconTheme: const IconThemeData(
                                  color: AppTheme.accentPrimary,
                                  size: 22,
                                ),
                                unselectedIconTheme: const IconThemeData(
                                  color: AppTheme.textMuted,
                                  size: 21,
                                ),
                                selectedLabelTextStyle: const TextStyle(
                                  color: AppTheme.accentPrimary,
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w600,
                                ),
                                unselectedLabelTextStyle: const TextStyle(
                                  color: AppTheme.textSecondary,
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w500,
                                ),
                                destinations: navItems
                                    .map(
                                      (n) => NavigationRailDestination(
                                        icon: Icon(n.icon),
                                        selectedIcon: Icon(n.selectedIcon),
                                        label: Text(n.label),
                                      ),
                                    )
                                    .toList(),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const Divider(height: 1, color: AppTheme.cardBorder),
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 8),
                      child: SyncIndicator(),
                    ),
                    IconButton(
                      icon: const Icon(Icons.logout_outlined, size: 20, color: AppTheme.textSecondary),
                      tooltip: 'Sign out',
                      onPressed: onSignOut,
                    ),
                    const SizedBox(height: 8),
                  ],
                ),
              ),
            ),
            Expanded(
              child: ColoredBox(
                color: AppTheme.pageBackground,
                child: child,
              ),
            ),
          ],
        ),
      );
    }

    // Mobile (< 600px): Bottom NavigationBar strictly <= 4 items; extras move to More sheet
    final hasOverflow = navItems.length > 4;
    final primaryCount = hasOverflow ? 3 : navItems.length;
    final primaryItems = navItems.take(primaryCount).toList();
    final overflowItems = hasOverflow ? navItems.skip(primaryCount).toList() : const <AppNavItem>[];
    final barSelectedIndex = selectedIndex < primaryCount ? selectedIndex : primaryCount;

    return Scaffold(
      backgroundColor: AppTheme.pageBackground,
      appBar: AppBar(
        title: Text(mobileTitle, overflow: TextOverflow.ellipsis),
        actions: [
          const Padding(
            padding: EdgeInsets.only(right: 6),
            child: Center(child: SyncIndicator()),
          ),
          IconButton(
            icon: const Icon(Icons.logout_outlined, size: 20),
            tooltip: 'Sign out',
            onPressed: onSignOut,
          ),
        ],
      ),
      body: child,
      bottomNavigationBar: Container(
        decoration: const BoxDecoration(
          border: Border(top: BorderSide(color: AppTheme.cardBorder, width: 0.5)),
        ),
        child: NavigationBar(
          selectedIndex: barSelectedIndex,
          onDestinationSelected: (i) {
            if (hasOverflow && i == primaryCount) {
              _showMoreSheet(context, overflowItems, primaryCount);
            } else {
              onSelectIndex(i);
            }
          },
          backgroundColor: AppTheme.surfaceElevated,
          indicatorColor: AppTheme.accentTint,
          elevation: 0,
          destinations: [
            ...primaryItems.map(
              (n) => NavigationDestination(
                icon: Icon(n.icon, color: AppTheme.textMuted, size: 22),
                selectedIcon: Icon(n.selectedIcon, color: AppTheme.accentPrimary, size: 22),
                label: n.label,
              ),
            ),
            if (hasOverflow)
              const NavigationDestination(
                icon: Icon(Icons.grid_view_outlined, color: AppTheme.textMuted, size: 22),
                selectedIcon: Icon(Icons.grid_view_rounded, color: AppTheme.accentPrimary, size: 22),
                label: 'More',
              ),
          ],
        ),
      ),
    );
  }

  void _showMoreSheet(
    BuildContext context,
    List<AppNavItem> overflowItems,
    int offset,
  ) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppTheme.surfacePrimary,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                child: Text(
                  '$roleLabel Menu',
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: AppTheme.textPrimary,
                  ),
                ),
              ),
              ...overflowItems.asMap().entries.map((entry) {
                final realIndex = offset + entry.key;
                final item = entry.value;
                final isSelected = realIndex == selectedIndex;
                return ListTile(
                  leading: Icon(
                    isSelected ? item.selectedIcon : item.icon,
                    color: isSelected ? AppTheme.accentPrimary : AppTheme.textSecondary,
                  ),
                  title: Text(
                    item.label,
                    style: TextStyle(
                      fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
                      color: isSelected ? AppTheme.accentPrimary : AppTheme.textPrimary,
                    ),
                  ),
                  selected: isSelected,
                  selectedTileColor: AppTheme.accentTint.withValues(alpha: 0.5),
                  onTap: () {
                    Navigator.of(ctx).pop();
                    onSelectIndex(realIndex);
                  },
                );
              }),
            ],
          ),
        ),
      ),
    );
  }
}
