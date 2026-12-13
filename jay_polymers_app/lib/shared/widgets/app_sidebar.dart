// ─────────────────────────────────────────────────────────────
// app_sidebar.dart — Desktop & Drawer navigation sidebar (Direction-inspired)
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

class AppSidebar extends StatefulWidget {
  final List<AppNavItem> navItems;
  final int selectedIndex;
  final ValueChanged<int> onTap;
  final VoidCallback onSignOut;
  final String roleLabel;
  final Widget? extraTopWidget;
  final bool collapsed;
  final bool showBorder;

  const AppSidebar({
    super.key,
    required this.navItems,
    required this.selectedIndex,
    required this.onTap,
    required this.onSignOut,
    required this.roleLabel,
    this.extraTopWidget,
    this.collapsed = false,
    this.showBorder = true,
  });

  @override
  State<AppSidebar> createState() => _AppSidebarState();
}

class _AppSidebarState extends State<AppSidebar> {
  final _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final compact = widget.collapsed;
    final filteredEntries = widget.navItems.asMap().entries.where((entry) {
      if (_query.trim().isEmpty) return true;
      return entry.value.label.toLowerCase().contains(_query.trim().toLowerCase());
    }).toList();

    return AnimatedContainer(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      width: compact ? 74 : 244,
      decoration: BoxDecoration(
        color: AppTheme.surfaceElevated,
        border: widget.showBorder
            ? const Border(
                right: BorderSide(color: AppTheme.cardBorder, width: 1),
              )
            : null,
      ),
      child: SafeArea(
        right: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SizedBox(height: 16),
            // Brand Header
            Padding(
              padding: EdgeInsets.symmetric(horizontal: compact ? 14 : 16),
              child: Row(
                mainAxisAlignment: compact ? MainAxisAlignment.center : MainAxisAlignment.start,
                children: [
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        colors: [AppTheme.accentPrimary, AppTheme.accentSecondary],
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                      ),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Icon(
                      Icons.water_drop_rounded,
                      size: 19,
                      color: AppTheme.accentText,
                    ),
                  ),
                  if (!compact) ...[
                    const SizedBox(width: 11),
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
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 2),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                            decoration: BoxDecoration(
                              color: AppTheme.surfaceHover,
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              widget.roleLabel.toUpperCase(),
                              style: const TextStyle(
                                color: AppTheme.textSecondary,
                                fontSize: 9.5,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.5,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (!compact) ...[
              const SizedBox(height: 14),
              if (widget.navItems.length > 3)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: SizedBox(
                    height: 36,
                    child: TextField(
                      controller: _searchCtrl,
                      onChanged: (v) => setState(() => _query = v),
                      style: const TextStyle(fontSize: 12.5, color: AppTheme.textPrimary),
                      decoration: InputDecoration(
                        hintText: 'Quick jump...',
                        hintStyle: const TextStyle(fontSize: 12, color: AppTheme.textMuted),
                        prefixIcon: const Icon(Icons.search_rounded, size: 16, color: AppTheme.textMuted),
                        suffixIcon: _query.isNotEmpty
                            ? IconButton(
                                icon: const Icon(Icons.close_rounded, size: 14, color: AppTheme.textMuted),
                                onPressed: () {
                                  _searchCtrl.clear();
                                  setState(() => _query = '');
                                },
                              )
                            : null,
                        filled: true,
                        fillColor: AppTheme.surfaceHover,
                        contentPadding: const EdgeInsets.symmetric(horizontal: 10),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                          borderSide: BorderSide.none,
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                          borderSide: BorderSide.none,
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                          borderSide: const BorderSide(color: AppTheme.accentPrimary, width: 1),
                        ),
                      ),
                    ),
                  ),
                ),
              if (widget.extraTopWidget != null) ...[
                const SizedBox(height: 8),
                widget.extraTopWidget!,
              ],
              const SizedBox(height: 10),
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                child: Text(
                  'WORKSPACE',
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    color: AppTheme.textMuted,
                    letterSpacing: 0.8,
                  ),
                ),
              ),
            ] else
              const SizedBox(height: 14),

            // Navigation Items
            Expanded(
              child: ListView.builder(
                padding: EdgeInsets.symmetric(horizontal: compact ? 10 : 12, vertical: 4),
                itemCount: filteredEntries.length,
                itemBuilder: (context, i) {
                  final index = filteredEntries[i].key;
                  final item = filteredEntries[i].value;
                  final selected = index == widget.selectedIndex;
                  return _SidebarNavTile(
                    icon: selected ? item.selectedIcon : item.icon,
                    label: item.label,
                    selected: selected,
                    collapsed: compact,
                    onTap: () => widget.onTap(index),
                  );
                },
              ),
            ),
            const Divider(height: 1, color: AppTheme.cardBorder),
            if (!compact)
              const Padding(
                padding: EdgeInsets.fromLTRB(14, 10, 14, 2),
                child: SyncIndicator(),
              ),
            Padding(
              padding: EdgeInsets.fromLTRB(compact ? 10 : 12, 8, compact ? 10 : 12, 12),
              child: _SidebarNavTile(
                icon: Icons.logout_rounded,
                label: 'Sign Out',
                selected: false,
                collapsed: compact,
                isDestructive: true,
                onTap: widget.onSignOut,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SidebarNavTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final bool collapsed;
  final bool isDestructive;
  final VoidCallback onTap;

  const _SidebarNavTile({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
    this.collapsed = false,
    this.isDestructive = false,
  });

  @override
  Widget build(BuildContext context) {
    final fgColor = isDestructive
        ? AppTheme.errorRed
        : (selected ? AppTheme.accentPrimary : AppTheme.textSecondary);

    final tile = Material(
      color: selected ? AppTheme.accentTint : Colors.transparent,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        hoverColor: selected ? AppTheme.accentTint : AppTheme.surfaceHover,
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: collapsed ? 0 : 12, vertical: 10),
          child: Row(
            mainAxisAlignment: collapsed ? MainAxisAlignment.center : MainAxisAlignment.start,
            children: [
              Icon(icon, size: 19, color: fgColor),
              if (!collapsed) ...[
                const SizedBox(width: 11),
                Expanded(
                  child: Text(
                    label,
                    style: TextStyle(
                      color: isDestructive
                          ? AppTheme.errorRed
                          : (selected ? AppTheme.accentPrimary : AppTheme.textPrimary),
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                      fontSize: 13,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (selected)
                  Container(
                    width: 6,
                    height: 6,
                    decoration: const BoxDecoration(
                      color: AppTheme.accentPrimary,
                      shape: BoxShape.circle,
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
    );

    return Padding(
      padding: const EdgeInsets.only(bottom: 3),
      child: collapsed ? Tooltip(message: label, child: tile) : tile,
    );
  }
}
