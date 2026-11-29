import 'package:go_router/go_router.dart';
import 'package:goal_master_admin/core/routing/routes_keys.dart';
import 'package:goal_master_admin/features/layout/presentation/manager/layout_cubit.dart';
import 'package:goal_master_admin/features/layout/presentation/manager/layout_state.dart';
import 'package:goal_master_admin/features/voice/tool_display.dart';

/// Where `open_screen {screen, id?}` (API.md «Round 3») lands in the manager app: a bottom tab of the home layout,
/// or a route pushed over what is showing (with its `extra`).
class ManagerScreenTarget {
  const ManagerScreenTarget.tab(NavBarElement this.tab)
      : route = null,
        extra = null;

  const ManagerScreenTarget.route(String this.route, {this.extra}) : tab = null;

  final NavBarElement? tab;
  final String? route;
  final Object? extra;

  @override
  bool operator ==(Object other) => other is ManagerScreenTarget && other.tab == tab && other.route == route && other.extra == extra;

  @override
  int get hashCode => Object.hash(tab, route, extra);

  @override
  String toString() => tab != null ? 'tab:${tab!.name}' : 'route:$route${extra == null ? '' : '($extra)'}';
}

/// The contract's screen keys → the app's real screens. Unknown keys → null (ignored).
ManagerScreenTarget? managerScreenTarget(VoiceScreenAction a) {
  switch (a.screen) {
    case 'home':
      return const ManagerScreenTarget.tab(NavBarElement.home);
    case 'bookings':
      return const ManagerScreenTarget.tab(NavBarElement.booking);
    case 'profile':
      return const ManagerScreenTarget.tab(NavBarElement.profile);
    case 'booking':
      // A booking's details need its id; without one, the bookings tab.
      return a.id == null ? const ManagerScreenTarget.tab(NavBarElement.booking) : ManagerScreenTarget.route(RoutesKeys.kBookingItemsDetails, extra: a.id);
    case 'add_booking':
      return const ManagerScreenTarget.route(RoutesKeys.kAddBooking);
    case 'customers':
      return const ManagerScreenTarget.route(RoutesKeys.kCustomerView);
    case 'monthly':
      return const ManagerScreenTarget.route(RoutesKeys.kMonthlyBookingView);
    case 'wallet':
      return const ManagerScreenTarget.route(RoutesKeys.kManagerWallet);
    case 'payment_settings':
      return const ManagerScreenTarget.route(RoutesKeys.kManagerPaymentSettings);
    case 'cancellation_policy':
      return const ManagerScreenTarget.route(RoutesKeys.kManagerCancellationPolicy);
    case 'subscription':
      return const ManagerScreenTarget.route(RoutesKeys.kManagerSubscription);
    case 'venue_profile':
      return const ManagerScreenTarget.route(RoutesKeys.kVenueProfile);
    case 'notifications':
      return const ManagerScreenTarget.route(RoutesKeys.kNotification);
    case 'support':
      return const ManagerScreenTarget.route(RoutesKeys.kSupportChat);
    case 'marketing':
      return const ManagerScreenTarget.route(RoutesKeys.kManagerMarketingCampaigns);
    case 'cancellation_exceptions':
      return const ManagerScreenTarget.route(RoutesKeys.kCancellationExceptions);
  }
  return null;
}

/// Opens [a] (the call is already shrunk to its bubble). A tab: back to the home layout on that tab. A screen: pushed
/// over what is showing, unless it is already on top. False for an unknown key.
bool openManagerScreen(VoiceScreenAction a, {required GoRouter router, LayoutCubit? layout}) {
  final t = managerScreenTarget(a);
  if (t == null) return false;
  if (t.tab != null) {
    router.go(RoutesKeys.kHome);
    layout?.changeSelectedNavBar(t.tab!);
    return true;
  }
  final matches = router.routerDelegate.currentConfiguration.matches;
  final top = matches.isEmpty ? null : matches.last.matchedLocation;
  if (top == t.route && t.extra == null) return true;
  router.push(t.route!, extra: t.extra);
  return true;
}
