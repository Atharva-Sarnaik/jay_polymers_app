import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';
import '../../core/theme/responsive.dart';
import 'app_sidebar.dart';
import 'sync_indicator.dart';

/// Unified responsive navigation shell with Hamburger Menu Drawer & collapsible Desktop bar:
/// - Desktop (>= 1024px): Direction-style top utility bar (with hamburger collapse toggle + breadcrumb) & collapsible sidebar
/// - Tablet (600–1023px): Top AppBar with hamburger Drawer + compact 76px NavigationRail
/// - Mobile (< 600px): Top AppBar with hamburger Drawer + clean bottom quick-nav bar
class AdaptiveShell extends StatefulWidget {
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
  State<AdaptiveShell> createState() => _AdaptiveShellState();
}

class _AdaptiveShellState extends State<AdaptiveShell> {
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  bool _sidebarCollapsed = false;

  String get _activeLabel {
    if (widget.navItems.isEmpty) return widget.mobileTitle;
    final idx = widget.selectedIndex.clamp(0, widget.navItems.length - 1);
    return widget.navItems[idx].label;
  }

  @override
  Widget build(BuildContext context) {
    final screen = Responsive.of(context);

    // Full slide-out Hamburger Drawer shared cleanly by Mobile and Tablet
    final hamburgerDrawer = Drawer(
      width: 272,
      backgroundColor: AppTheme.surfaceElevated,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.horizontal(right: Radius.circular(16)),
      ),
      child: AppSidebar(
        navItems: widget.navItems,
        selectedIndex: widget.selectedIndex,
        roleLabel: widget.roleLabel,
        extraTopWidget: widget.extraTopWidget,
        showBorder: false,
        onTap: (i) {
          Navigator.of(context).pop();
          widget.onSelectIndex(i);
        },
        onSignOut: () {
          Navigator.of(context).pop();
          widget.onSignOut();
        },
      ),
    );

    if (screen == ScreenSize.desktop) {
      return Scaffold(
        backgroundColor: AppTheme.pageBackground,
        body: Row(
          children: [
            AppSidebar(
              navItems: widget.navItems,
              selectedIndex: widget.selectedIndex,
              roleLabel: widget.roleLabel,
              collapsed: _sidebarCollapsed,
              onTap: widget.onSelectIndex,
              onSignOut: widget.onSignOut,
              extraTopWidget: widget.extraTopWidget,
            ),
            Expanded(
              child: Column(
                children: [
                  _DesktopTopBar(
                    collapsed: _sidebarCollapsed,
                    roleLabel: widget.roleLabel,
                    activeLabel: _activeLabel,
                    onToggleSidebar: () => setState(() => _sidebarCollapsed = !_sidebarCollapsed),
                    onSignOut: widget.onSignOut,
                  ),
                  Expanded(
                    child: ColoredBox(
                      color: AppTheme.pageBackground,
                      child: widget.child,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    if (screen == ScreenSize.tablet) {
      return Scaffold(
        key: _scaffoldKey,
        backgroundColor: AppTheme.pageBackground,
        drawer: hamburgerDrawer,
        appBar: AppBar(
          leading: IconButton(
            icon: const Icon(Icons.menu_rounded),
            tooltip: 'Open Menu',
            onPressed: () => _scaffoldKey.currentState?.openDrawer(),
          ),
          title: Row(
            children: [
              Text(
                widget.roleLabel,
                style: const TextStyle(color: AppTheme.textMuted, fontSize: 14, fontWeight: FontWeight.w500),
              ),
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 6),
                child: Text('/', style: TextStyle(color: AppTheme.textMuted, fontSize: 14)),
              ),
              Expanded(
                child: Text(
                  _activeLabel,
                  style: const TextStyle(color: AppTheme.textPrimary, fontSize: 15, fontWeight: FontWeight.w700),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          actions: [
            const Padding(
              padding: EdgeInsets.only(right: 8),
              child: Center(child: SyncIndicator()),
            ),
            IconButton(
              icon: const Icon(Icons.logout_outlined, size: 20),
              tooltip: 'Sign out',
              onPressed: widget.onSignOut,
            ),
          ],
        ),
        body: Row(
          children: [
            Container(
              width: 76,
              decoration: const BoxDecoration(
                color: AppTheme.surfaceElevated,
                border: Border(
                  right: BorderSide(color: AppTheme.cardBorder, width: 1),
                ),
              ),
              child: SafeArea(
                child: Column(
                  children: [
                    const SizedBox(height: 10),
                    Expanded(
                      child: LayoutBuilder(
                        builder: (context, constraints) => SingleChildScrollView(
                          child: ConstrainedBox(
                            constraints: BoxConstraints(minHeight: constraints.maxHeight),
                            child: IntrinsicHeight(
                              child: NavigationRail(
                                selectedIndex: widget.selectedIndex.clamp(0, widget.navItems.length - 1),
                                onDestinationSelected: widget.onSelectIndex,
                                backgroundColor: Colors.transparent,
                                indicatorColor: AppTheme.accentTint,
                                labelType: NavigationRailLabelType.all,
                                minWidth: 74,
                                selectedIconTheme: const IconThemeData(
                                  color: AppTheme.accentPrimary,
                                  size: 21,
                                ),
                                unselectedIconTheme: const IconThemeData(
                                  color: AppTheme.textMuted,
                                  size: 20,
                                ),
                                selectedLabelTextStyle: const TextStyle(
                                  color: AppTheme.accentPrimary,
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w600,
                                ),
                                unselectedLabelTextStyle: const TextStyle(
                                  color: AppTheme.textSecondary,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w500,
                                ),
                                destinations: widget.navItems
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
                  ],
                ),
              ),
            ),
            Expanded(
              child: ColoredBox(
                color: AppTheme.pageBackground,
                child: widget.child,
              ),
            ),
          ],
        ),
      );
    }

    // Mobile (< 600px): Hamburger Drawer in top-left AppBar + clean <=4 item footer bar (no duplicate Menu tab)
    final footerItems = widget.navItems.take(4).toList();

    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: AppTheme.pageBackground,
      drawer: hamburgerDrawer,
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.menu_rounded),
          tooltip: 'Open Menu',
          onPressed: () => _scaffoldKey.currentState?.openDrawer(),
        ),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _activeLabel,
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: AppTheme.textPrimary),
              overflow: TextOverflow.ellipsis,
            ),
            Text(
              widget.mobileTitle,
              style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w500, color: AppTheme.textMuted),
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
        actions: const [
          Padding(
            padding: EdgeInsets.only(right: 12),
            child: Center(child: SyncIndicator()),
          ),
        ],
      ),
      body: widget.child,
      bottomNavigationBar: Container(
        decoration: const BoxDecoration(
          color: AppTheme.surfaceElevated,
          border: Border(top: BorderSide(color: AppTheme.cardBorder, width: 1)),
        ),
        child: SafeArea(
          top: false,
          child: SizedBox(
            height: 60,
            child: Row(
              children: footerItems.asMap().entries.map((entry) {
                final index = entry.key;
                final item = entry.value;
                final selected = index == widget.selectedIndex;
                return Expanded(
                  child: InkWell(
                    onTap: () => widget.onSelectIndex(index),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                          decoration: BoxDecoration(
                            color: selected ? AppTheme.accentTint : Colors.transparent,
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Icon(
                            selected ? item.selectedIcon : item.icon,
                            color: selected ? AppTheme.accentPrimary : AppTheme.textMuted,
                            size: 21,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          item.label,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                            color: selected ? AppTheme.accentPrimary : AppTheme.textSecondary,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                );
              }).toList(),
            ),
          ),
        ),
      ),
    );
  }
}

class _DesktopTopBar extends StatelessWidget {
  final bool collapsed;
  final String roleLabel;
  final String activeLabel;
  final VoidCallback onToggleSidebar;
  final VoidCallback onSignOut;

  const _DesktopTopBar({
    required this.collapsed,
    required this.roleLabel,
    required this.activeLabel,
    required this.onToggleSidebar,
    required this.onSignOut,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 54,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      decoration: const BoxDecoration(
        color: AppTheme.surfaceElevated,
        border: Border(bottom: BorderSide(color: AppTheme.cardBorder, width: 1)),
      ),
      child: Row(
        children: [
          IconButton(
            icon: Icon(collapsed ? Icons.menu_open_rounded : Icons.menu_rounded, size: 20, color: AppTheme.textSecondary),
            tooltip: collapsed ? 'Expand navigation menu' : 'Collapse navigation menu',
            onPressed: onToggleSidebar,
          ),
          const SizedBox(width: 8),
          Text(
            roleLabel,
            style: const TextStyle(color: AppTheme.textMuted, fontSize: 13, fontWeight: FontWeight.w500),
          ),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 8),
            child: Icon(Icons.chevron_right_rounded, size: 16, color: AppTheme.textMuted),
          ),
          Text(
            activeLabel,
            style: const TextStyle(color: AppTheme.textPrimary, fontSize: 13.5, fontWeight: FontWeight.w600),
          ),
          const Spacer(),
          const SyncIndicator(),
          const SizedBox(width: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: AppTheme.surfaceHover,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: AppTheme.cardBorder, width: 1),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.person_outline_rounded, size: 14, color: AppTheme.textSecondary),
                const SizedBox(width: 6),
                Text(
                  roleLabel,
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppTheme.textPrimary),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
