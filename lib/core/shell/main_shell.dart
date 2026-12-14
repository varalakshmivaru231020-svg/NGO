import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../../core/theme/app_theme.dart';
import '../../core/auth/role_auth.dart';
import '../../features/notifications/notification_store.dart';
import '../../features/approvals/approval_store.dart';
import '../../features/settings/profile_store.dart';
import '../../features/settings/org_store.dart';

const _brand600 = Color(0xFFFF9933);
const _coral500 = Color(0xFFF2685E);

// ── nav item descriptor ───────────────────────────────────────────────
class _N {
  const _N(this.icon, this.filled, this.label, this.route, {this.badge, this.module});
  final IconData icon, filled;
  final String label, route;
  final int? badge;
  final String? module; // null = always visible
  bool active(String loc) =>
      route == '/dashboard' ? (loc == '/dashboard' || loc == '/') : loc.startsWith(route);
  bool visible() => module == null || canAccess(module!);
}

// ── section descriptors ───────────────────────────────────────────────
const _main = [
  _N(Icons.dashboard_outlined,         Icons.dashboard,           'Dashboard',       '/dashboard'),
  _N(Icons.people_outlined,            Icons.people,              'Donors',          '/donors',           module: 'donors'),
  _N(Icons.receipt_long_outlined,      Icons.receipt_long,        'Donations',       '/donations',        module: 'donations'),
  _N(Icons.school_outlined,            Icons.school,              'Students',        '/students',         module: 'students'),
  _N(Icons.badge_outlined,             Icons.badge,               'Staff',           '/staff',            module: 'staff'),
  _N(Icons.account_balance_wallet_outlined, Icons.account_balance_wallet, 'Payroll',    '/payroll',          module: 'payroll'),
];

const _mgmt = [
  _N(Icons.business_outlined,          Icons.business,            'Offices',         '/offices',          module: 'offices'),
  _N(Icons.link_rounded,               Icons.link,                'Payment Links',   '/payment-links',    module: 'payments'),
  _N(Icons.cake_outlined,              Icons.cake,                'Reminders',       '/reminders',        module: 'reminders'),
  _N(Icons.track_changes_outlined,     Icons.track_changes,       'Donation Tracker','/donation-tracker', module: 'tracker'),
  _N(Icons.bar_chart_rounded,          Icons.bar_chart_rounded,   'Reports',         '/reports',          module: 'reports'),
  _N(Icons.emoji_events_outlined,      Icons.emoji_events,        'Achievements',    '/achievements',     module: 'achievements'),
];

const _acct = [
  _N(Icons.notifications_outlined,     Icons.notifications,       'Notifications',   '/notifications'),
  _N(Icons.payments_outlined,          Icons.payments,            'Expenses',        '/expenses',         module: 'expenses'),
  _N(Icons.swap_horiz_rounded,         Icons.swap_horiz_rounded,  'Bank Fund Transfer','/fund-transfers',  module: 'fund_transfers'),
  _N(Icons.donut_large_outlined,       Icons.donut_large,         'Fund Utilization', '/fund-utilization', module: 'fund_transfers'),
  // Approvals is Super-Admin only ('approvals' is granted to no role → admins only).
  _N(Icons.fact_check_outlined,        Icons.fact_check,          'Approvals',       '/approvals', module: 'approvals'),
  _N(Icons.location_city_outlined,     Icons.location_city,       'Centre',          '/centres',   module: 'settings'),
  _N(Icons.settings_outlined,          Icons.settings,            'Settings',        '/settings',  module: 'settings'),
  _N(Icons.help_outline_rounded,       Icons.help_rounded,        'Help',            '/help'),
];

// ── bottom tab bar (mobile only) ──────────────────────────────────────
// Module-tagged like the sidebar so restricted roles don't get tabs for
// screens they can't use (the sidebar filtered; this bar didn't).
const _tabs = [
  _N(Icons.dashboard_outlined,    Icons.dashboard,         'Home',      '/dashboard'),
  _N(Icons.people_outlined,       Icons.people,            'Donors',    '/donors',    module: 'donors'),
  _N(Icons.receipt_long_outlined, Icons.receipt_long,      'Donations', '/donations', module: 'donations'),
  _N(Icons.school_outlined,       Icons.school,            'Students',  '/students',  module: 'students'),
  _N(Icons.grid_view_outlined,    Icons.grid_view_rounded, 'More',      '/more'),
];

int _tabIdxOf(List<_N> tabs, String loc) {
  for (int i = 1; i < tabs.length - 1; i++) {
    if (loc.startsWith(tabs[i].route)) return i;
  }
  if (loc == '/dashboard' || loc == '/') return 0;
  return tabs.length - 1; // everything else lives under More
}

// ══════════════════════════════════════════════════════════════════════
// SHELL
// ══════════════════════════════════════════════════════════════════════
class MainShell extends StatelessWidget {
  const MainShell({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final loc   = GoRouterState.of(context).matchedLocation;
    final width = MediaQuery.of(context).size.width;

    if (width >= 700) {
      return Scaffold(
        body: Row(children: [
          _Sidebar(loc: loc, extended: width >= 1060),
          Expanded(child: child),
        ]),
      );
    }

    final tabs = _tabs.where((t) => t.visible()).toList();
    return Scaffold(
      body: child,
      bottomNavigationBar: Container(
        decoration: BoxDecoration(
          color: context.cardBg,
          border: Border(top: BorderSide(color: context.border)),
        ),
        child: NavigationBar(
          selectedIndex: _tabIdxOf(tabs, loc),
          backgroundColor: context.cardBg,
          elevation: 0,
          labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
          onDestinationSelected: (i) => context.go(tabs[i].route),
          destinations: tabs.map((t) => NavigationDestination(
            icon: Icon(t.icon), selectedIcon: Icon(t.filled), label: t.label,
          )).toList(),
        ),
      ),
    );
  }
}

// ══════════════════════════════════════════════════════════════════════
// SIDEBAR
// ══════════════════════════════════════════════════════════════════════
class _Sidebar extends StatelessWidget {
  const _Sidebar({required this.loc, required this.extended});
  final String loc;
  final bool extended;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: extended ? 224 : 68,
      decoration: BoxDecoration(
        color: context.cardBg,
        border: Border(right: BorderSide(color: context.border)),
      ),
      child: Column(children: [
        // ── logo ────────────────────────────────────────────────
        SafeArea(bottom: false, child: _Logo(extended: extended)),
        Divider(height: 1, color: context.border),
        // ── nav items ───────────────────────────────────────────
        Expanded(child: SingleChildScrollView(
          physics: const BouncingScrollPhysics(),
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            ..._main.where((n) => n.visible()).map((n) => _NavRow(n: n, loc: loc, ext: extended)),
            if (_mgmt.any((n) => n.visible())) ...[
              _Divider(label: 'Management', ext: extended),
              ..._mgmt.where((n) => n.visible()).map((n) => _NavRow(n: n, loc: loc, ext: extended)),
            ],
            _Divider(label: 'Account', ext: extended),
            ..._acct.where((n) => n.visible()).map((n) => _NavRow(n: n, loc: loc, ext: extended)),
          ]),
        )),
        // ── profile footer ──────────────────────────────────────
        Divider(height: 1, color: context.border),
        _Footer(extended: extended),
      ]),
    );
  }
}

// ── Logo ──────────────────────────────────────────────────────────────
class _Logo extends StatelessWidget {
  const _Logo({required this.extended});
  final bool extended;
  @override
  Widget build(BuildContext context) {
    // Reads the live org profile so an uploaded logo / renamed org shows here
    // immediately and after a reload. Falls back to the foundation brand logo.
    return ValueListenableBuilder<OrgData>(
      valueListenable: orgProfile,
      builder: (context, org, _) {
        final logo = org.logoBytes;
        final icon = Container(
          width: 36, height: 36,
          decoration: const BoxDecoration(color: Colors.white, shape: BoxShape.circle),
          clipBehavior: Clip.hardEdge,
          child: logo != null
              ? Image.memory(logo, fit: BoxFit.cover, width: 36, height: 36)
              : Image.asset(brandLogoAsset, fit: BoxFit.contain, width: 36, height: 36),
        );
        if (!extended) {
          return Padding(padding: const EdgeInsets.symmetric(vertical: 14), child: Center(child: icon));
        }
        return Padding(
          padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
          child: Row(children: [
            icon, const SizedBox(width: 10),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(org.shortName, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w900,
                  letterSpacing: -0.4, color: context.textPrimary), overflow: TextOverflow.ellipsis),
              if (org.tagline.isNotEmpty)
                Text(org.tagline, style: TextStyle(fontSize: 10, color: context.textSub, fontWeight: FontWeight.w600), overflow: TextOverflow.ellipsis),
            ])),
          ]),
        );
      },
    );
  }
}

// ── Section divider / label ───────────────────────────────────────────
class _Divider extends StatelessWidget {
  const _Divider({required this.label, required this.ext});
  final String label;
  final bool ext;
  @override
  Widget build(BuildContext context) {
    if (!ext) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Center(child: Container(
          width: 22, height: 1,
          decoration: BoxDecoration(
            color: context.border,
            borderRadius: BorderRadius.circular(1),
          ),
        )),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 3),
      child: Text(label.toUpperCase(),
        style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w900,
            color: context.textHint, letterSpacing: 1.0)),
    );
  }
}

// ── Single nav row ────────────────────────────────────────────────────
class _NavRow extends StatelessWidget {
  const _NavRow({required this.n, required this.loc, required this.ext});
  final _N n;
  final String loc;
  final bool ext;
  @override
  Widget build(BuildContext context) {
    // The Notifications row shows the live unread count and updates the moment
    // notifications are read.
    if (n.route == '/notifications') {
      return ValueListenableBuilder<int>(
        valueListenable: unreadNotifCount,
        builder: (context, count, _) => _row(context, count > 0 ? count : null),
      );
    }
    // The Approvals row shows the live pending-request count — only ever
    // built for a Super Admin (the only role this nav item is visible to),
    // matching who GET /approvals/stats is restricted to.
    if (n.route == '/approvals') {
      refreshPendingApprovalsCount();
      return ValueListenableBuilder<int>(
        valueListenable: pendingApprovalsCount,
        builder: (context, count, _) => _row(context, count > 0 ? count : null),
      );
    }
    return _row(context, n.badge);
  }

  Widget _row(BuildContext context, int? badge) {
    final active = n.active(loc);
    return GestureDetector(
      onTap: () => context.go(n.route),
      behavior: HitTestBehavior.opaque,
      child: Stack(clipBehavior: Clip.none, children: [
        if (active)
          Positioned(
            left: 0, top: 4, bottom: 4,
            child: Container(
              width: 3,
              decoration: BoxDecoration(
                color: _brand600,
                borderRadius: const BorderRadius.only(topRight: Radius.circular(3), bottomRight: Radius.circular(3)),
              ),
            ),
          ),
        AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          margin: const EdgeInsets.symmetric(horizontal: 7, vertical: 1.5),
          padding: ext
              ? const EdgeInsets.symmetric(horizontal: 10, vertical: 9)
              : const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(
            color: active ? _brand600.withValues(alpha: 0.12) : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
          ),
          child: ext
              ? Row(children: [
                  Icon(active ? n.filled : n.icon,
                      color: active ? _brand600 : context.textSub, size: 19),
                  const SizedBox(width: 10),
                  Expanded(child: Text(n.label,
                      style: TextStyle(fontSize: 13, fontWeight: active ? FontWeight.w800 : FontWeight.w600,
                          color: active ? _brand600 : context.textPrimary),
                      overflow: TextOverflow.ellipsis)),
                  if (badge != null)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                      decoration: BoxDecoration(color: _coral500, borderRadius: BorderRadius.circular(8)),
                      child: Text('$badge',
                          style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w900))),
                ])
              : Center(
                  child: Stack(clipBehavior: Clip.none, children: [
                    Icon(active ? n.filled : n.icon,
                        color: active ? _brand600 : context.textSub, size: 22),
                    if (badge != null)
                      Positioned(
                        right: -5, top: -3,
                        child: Container(
                          width: 15, height: 15,
                          decoration: const BoxDecoration(color: _coral500, shape: BoxShape.circle),
                          child: Center(child: Text('$badge',
                              style: const TextStyle(color: Colors.white, fontSize: 8.5, fontWeight: FontWeight.w900))))),
                  ]),
                ),
        ),
      ]),
    );
  }
}

// ── Profile footer ────────────────────────────────────────────────────
class _Footer extends StatelessWidget {
  const _Footer({required this.extended});
  final bool extended;
  static const _grad = BoxDecoration(
    gradient: LinearGradient(colors: [Color(0xFFE07C1F), Color(0xFFFFB25E)]),
    shape: BoxShape.circle,
  );
  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.all(9),
        child: ValueListenableBuilder<ProfileData>(
          valueListenable: adminProfile,
          builder: (context, profile, _) {
            // Admin shows the editable profile (name/photo); role members show their login.
            final roleInitials = currentLoggedInRole?.name.trim().split(' ')
                .where((w) => w.isNotEmpty).map((w) => w[0].toUpperCase()).take(2).join();
            final initials = isAdmin ? profile.initials : (roleInitials?.isNotEmpty == true ? roleInitials! : 'U');
            final displayName = isAdmin ? profile.name : (currentLoggedInRole?.name ?? 'User');
            final photo = isAdmin ? profile.photoBytes : null;

            Widget avatar(double d) => Container(
              width: d, height: d, decoration: _grad, clipBehavior: Clip.hardEdge,
              child: photo != null
                ? Image.memory(photo, fit: BoxFit.cover, width: d, height: d)
                : isAdmin
                  ? Container(color: Colors.white, child: Image.asset(brandLogoAsset, fit: BoxFit.cover, alignment: Alignment.centerLeft, width: d, height: d))
                  : Center(child: Text(initials,
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 11))));

            return GestureDetector(
              onTap: () => context.go('/settings'),
              child: extended
                  ? Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                      decoration: BoxDecoration(
                        color: context.surface2,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(children: [
                        avatar(32),
                        const SizedBox(width: 9),
                        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(displayName,
                              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: context.textPrimary), overflow: TextOverflow.ellipsis),
                          Text(isAdmin ? 'Administrator' : 'Role Member',
                              style: TextStyle(fontSize: 10.5, color: context.textSub, fontWeight: FontWeight.w500)),
                        ])),
                        Icon(Icons.settings_outlined, size: 15, color: context.textSub),
                      ]),
                    )
                  : avatar(38),
            );
          },
        ),
      ),
    );
  }
}
