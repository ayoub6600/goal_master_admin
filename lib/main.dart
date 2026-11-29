import 'dart:async';
import 'dart:io';

import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart' show kReleaseMode;
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:goal_master_admin/features/support/support_chat_view.dart';
import 'package:goal_master_admin/features/support/support_repo.dart';
import 'package:goal_master_admin/features/support/support_reply_banner.dart';
import 'package:goal_master_admin/features/voice/incoming_voice_call_screen.dart';
import 'package:goal_master_admin/features/voice/manager_screens.dart';
import 'package:goal_master_admin/features/voice/voice_api.dart';
import 'package:goal_master_admin/features/voice/voice_call_bubble.dart';
import 'package:goal_master_admin/core/app_update/app_update_gate.dart';
import 'package:goal_master_admin/core/databases/api/end_points.dart';
import 'package:goal_master_admin/core/components/keys_values.dart';
import 'package:goal_master_admin/core/components/preference_utility.dart';
import 'package:goal_master_admin/core/routing/app_router.dart';
import 'package:goal_master_admin/core/routing/appstart_state.dart';
import 'package:goal_master_admin/core/routing/routes_keys.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:goal_master_admin/core/services/notification_navigation_service.dart';
import 'package:goal_master_admin/core/services/push_notification_service.dart';
import 'package:goal_master_admin/core/services/service_locator.dart';
import 'package:goal_master_admin/firebase_options.dart';
import 'package:goal_master_admin/core/styles/app_colors.dart';
import 'package:goal_master_admin/features/booking/data/repo/booking_repo.dart';
import 'package:goal_master_admin/features/booking/presentation/manager/add_customer_cubit/add_customer_cubit.dart';
import 'package:goal_master_admin/features/layout/presentation/manager/layout_cubit.dart';
import 'package:goal_master_admin/features/notification/data/repo/notifaction_repo.dart';
import 'package:goal_master_admin/features/notification/manager/notification_cubit/notification_cubit.dart';
import 'package:goal_master_admin/features/profail/data/repo/profile_repo_imp.dart';
import 'package:goal_master_admin/features/profail/presentation/manager/customer_cubit/customer_cubit.dart';
import 'package:goal_master_admin/features/profail/presentation/manager/profile_cubit/profile_cubit.dart';
import 'package:oktoast/oktoast.dart';
import 'package:permission_handler/permission_handler.dart';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'core/components/no_internet_page.dart';
import 'package:goal_master_admin/features/booking/presentation/manager/manager_customers_cubit/manager_customers_cubit.dart';
import 'package:goal_master_admin/core/components/skeletons.dart';

final FlutterLocalNotificationsPlugin flutterLocalNotificationsPlugin =
    FlutterLocalNotificationsPlugin();
Future<void> main() async {
  // A real, unconditional check — not `assert`, which release builds strip.
  // Deliberately BEFORE `runZonedGuarded`: that zone's error handler below
  // only logs and swallows errors, so a throw from inside it would silently
  // stop short of `runApp()` without ever surfacing anywhere. Thrown here,
  // it propagates as a genuine uncaught top-level exception instead — a
  // release build made without a valid production --dart-define=API_BASE
  // must fail loudly, not ship an app that talks to localhost or a LAN
  // address.
  if (kReleaseMode) {
    final violation = EndPoints.releaseSafetyViolation;
    if (violation != null) {
      throw StateError('Release build refused: $violation');
    }
  }

  await runZonedGuarded(() async {
    WidgetsFlutterBinding.ensureInitialized();

    FlutterError.onError = (FlutterErrorDetails details) {
      FlutterError.presentError(details);
      print('🔥 Caught Flutter error: ${details.exception}');
    };

    await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
    await SharedPreferenceUtil.getInstance();
    setupServiceLocator();

    try {
      if (Platform.isAndroid || Platform.isIOS) {
        await requestNotificationPermission();
        await _initializeNotifications();
        await PushNotificationService.initialize();
        await PushNotificationService.registerTokenIfLoggedIn();
      }
    } catch (e, s) {
      print("🔥 Notification init error: $e\n$s");
    }

    // طباعة البيانات المحفوظة للتحقق (مفيد للاختبار)
    AppStartCubit.debugPrintSavedData();

    // «كابتن أيوب يتصل»: venue-approval rings arrive as `type: voice_call`
    // pushes; the ring screen opens on top of whatever is showing.
    VoiceRinger.configure(
      navigatorKey: parentKey,
      backend: () => VoiceApi(),
      ready: _pastStartScreens,
    );
    FirebaseMessaging.onMessage.listen((message) {
      VoiceRinger.handlePush(message.data);
    });
    WidgetsBinding.instance.addObserver(_VoiceResumeWatcher());

    // App opened by tapping a notification while backgrounded (not terminated).
    FirebaseMessaging.onMessageOpenedApp
        .listen(NotificationNavigationService.handleMessageTap);

    // A customer-service reply while the app is open: the open thread just
    // fetches it; anywhere else a banner leads to it.
    FirebaseMessaging.onMessage.listen((message) {
      if (message.data['type']?.toString() !=
          NotificationNavigationService.supportChat) {
        return;
      }
      if (SupportChatView.refreshIfOpen()) return;
      SupportRepo.unread.value = SupportRepo.unread.value + 1;
      showSupportReplyBanner(
        message.notification?.body ?? 'لديك رد جديد',
        () {
          if (AppRouter.hasRouter) {
            AppRouter.router.push(RoutesKeys.kSupportChat);
          }
        },
      );
    });

    runApp(const MyApp());

    // App launched fresh by tapping a notification (was fully terminated).
    NotificationNavigationService.handleInitialMessage();

    // A ring whose push was lost (or arrived while the app was closed).
    _checkIncomingVoiceCall();
  }, (e, s) {
    print("🔥 Zone error: $e\n$s");
  });
}

/// Past the splash / onboarding / login: a ring pushed there would be swept away by their redirects.
bool _pastStartScreens() {
  if (SharedPreferenceUtil.getString(PrefKey.login) != 'true' || !AppRouter.hasRouter) return false;
  final path = AppRouter.router.routerDelegate.currentConfiguration.uri.path;
  return path.isNotEmpty &&
      path != RoutesKeys.kSplashView &&
      path != RoutesKeys.kOnboarding &&
      path != RoutesKeys.kLogin;
}

void _checkIncomingVoiceCall() {
  if (SharedPreferenceUtil.getString(PrefKey.login) != 'true') return;
  VoiceRinger.checkIncoming();
}

/// On every return to the app: is Captain Ayoub ringing? (`GET voice/calls/incoming`, at most every 30 s.)
class _VoiceResumeWatcher with WidgetsBindingObserver {
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _checkIncomingVoiceCall();
  }
}

// Future<void> main() async {
//   WidgetsFlutterBinding.ensureInitialized();

//   await SharedPreferenceUtil.getInstance();
//   setupServiceLocator();
//   await requestNotificationPermission(); // ✅ طلب الصلاحيات
//   await _initializeNotifications(); // ✅ iOS + Android init

//   // طباعة البيانات المحفوظة للتحقق (مفيد للاختبار)
//   AppStartCubit.debugPrintSavedData();

//   runApp(const MyApp());
// }

Future<void> _initializeNotifications() async {
  // ANDROID init
  const AndroidInitializationSettings androidInitSettings =
      AndroidInitializationSettings('@mipmap/ic_launcher');

  // iOS init (Darwin)
  const DarwinInitializationSettings iosInitSettings =
      DarwinInitializationSettings(
    requestAlertPermission: false, // هنطلبها لاحقًا بدالة منفصلة
    requestBadgePermission: false,
    requestSoundPermission: false,
  );

  // لازم تضم الاثنين معًا
  const InitializationSettings initSettings = InitializationSettings(
    android: androidInitSettings,
    iOS: iosInitSettings,
  );

  await flutterLocalNotificationsPlugin.initialize(
    initSettings,
    // مهم لـ iOS عشان لما يضغط على الإشعار نعرف نوجّه
    onDidReceiveNotificationResponse: (NotificationResponse response) async {
      final payload = response.payload;
      if (payload == RoutesKeys.kNotification) {
        // افتح صفحة الإشعارات
      }
    },
  );
}

Future<void> requestNotificationPermission() async {
  // Android 13+ إذن الإشعارات
  final status = await Permission.notification.status;
  if (!status.isGranted) {
    await Permission.notification.request();
  }

  // iOS: لازم من خلال البلجن نفسه
  await flutterLocalNotificationsPlugin
      .resolvePlatformSpecificImplementation<
          IOSFlutterLocalNotificationsPlugin>()
      ?.requestPermissions(
        alert: true,
        badge: true,
        sound: true,
      );
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  static final ValueNotifier<bool> hasInternet = ValueNotifier(true);

  /// Online when at least one link is something other than `none`.
  static bool isOnline(List<ConnectivityResult> results) =>
      results.any((r) => r != ConnectivityResult.none);

  // مراقبة الاتصال بالإنترنت
  static void startConnectivityListener() {
    // connectivity_plus 6 reports a LIST of links; comparing the list with
    // `none` was never true, so the no-internet page never showed.
    Connectivity().onConnectivityChanged.listen((results) async {
      hasInternet.value = isOnline(results);
    });
  }

  String _mapStatusToRoute(AppStartStatus status) {
    switch (status) {
      case AppStartStatus.onboarding:
        return RoutesKeys.kOnboarding;
      case AppStartStatus.unauthenticated:
        return RoutesKeys.kLogin;
      case AppStartStatus.authenticated:
        return RoutesKeys.kHome;
      default:
        return RoutesKeys.kHome;
    }
  }

  @override
  Widget build(BuildContext context) {
    // بدء مراقبة الاتصال
    startConnectivityListener();
    return BlocProvider(
      create: (_) => AppStartCubit(),
      child: BlocBuilder<AppStartCubit, AppStartState>(
        builder: (context, state) {
          if (state.status == AppStartStatus.checking) {
            return const MaterialApp(
              debugShowCheckedModeBanner: false,
              home: Scaffold(
                backgroundColor: Colors.white,
                body: Center(child: SoftSpinner(size: 28)),
              ),
            );
          }

          final initialRoute = _mapStatusToRoute(state.status);

          return ValueListenableBuilder<bool>(
            valueListenable: MyApp.hasInternet,
            builder: (context, hasInternet, _) {
              if (!hasInternet) {
                return NoInternetPage(
                  onRetry: () async {
                    final results = await Connectivity().checkConnectivity();
                    if (MyApp.isOnline(results)) {
                      MyApp.hasInternet.value = true;
                    }
                  },
                );
              }
              return MultiBlocProvider(
                providers: [
                  BlocProvider(
                    create: (_) => NotificationCubit(
                      notificationRepo: getIt<NotificationRepo>(),
                      userId: SharedPreferenceUtil.getInt(PrefKey.userId),
                      onVisualNotification: (notification) async {
                        // ✅ اجعل NotificationDetails تشمل iOS + Android
                        const androidDetails = AndroidNotificationDetails(
                          'goal_channel_id',
                          'Goal Notifications',
                          channelDescription:
                              'Notifications from Goal Master Admin',
                          importance: Importance.max,
                          priority: Priority.high,
                          playSound: true,
                          icon: '@mipmap/ic_launcher',
                          styleInformation: BigPictureStyleInformation(
                            DrawableResourceAndroidBitmap('logo_goal'),
                            largeIcon:
                                DrawableResourceAndroidBitmap('logo_goal'),
                            contentTitle: '📣 مدير الملعب',
                            summaryText: null,
                          ),
                        );

                        const iosDetails = DarwinNotificationDetails(
                          presentAlert: true,
                          presentBadge: true,
                          presentSound: true,
                          threadIdentifier: 'admin_notifications',
                        );

                        const details = NotificationDetails(
                          android: androidDetails,
                          iOS: iosDetails,
                        );

                        await flutterLocalNotificationsPlugin.show(
                          0,
                          '📣 مدير الملعب',
                          notification.data.message,
                          details,
                          payload: RoutesKeys.kNotification,
                        );
                      },
                    )
                      // Started here, once per cubit — NOT from the
                      // ScreenUtilInit builder below, which re-runs on every
                      // rotation and used to open another socket, polling
                      // timer and FCM listener each time.
                      ..startSocket()
                      ..listenForForegroundFcm(),
                    // Eager, so the socket starts at launch as it did when
                    // the builder below forced the cubit into existence.
                    lazy: false,
                  ),
                  BlocProvider(
                    create: (_) => AddCustomerCubit(getIt<BookingRepo>()),
                  ),
                  // The manager's own customer book, shared with the booking
                  // flow so a customer added mid-booking is immediately
                  // selectable.
                  BlocProvider(
                    create: (_) =>
                        ManagerCustomersCubit(getIt<BookingRepo>()),
                  ),
                  BlocProvider(create: (_) => LayoutCubit()),
                  BlocProvider(
                    create: (_) =>
                        ProfileCubit(getIt<ProfileRepoImp>())..getProfile(),
                  ),
                  BlocProvider(
                    create: (_) =>
                        CustomerCubit(bookingRepo: getIt<ProfileRepoImp>()),
                  ),
                ],
                child: ScreenUtilInit(
                  designSize: const Size(390, 844),
                  // Re-runs on every MediaQuery size change (rotation): no
                  // side effects and nothing created per call in here.
                  builder: (_, __) => Builder(
                    builder: (context) {
                      return OKToast(
                        child: AppUpdateGate(
                          appKey: 'manager',
                          child: MaterialApp.router(
                            title: "Goal Master Admin",
                            theme: ThemeData(
                              colorScheme: ColorScheme.fromSeed(
                                  seedColor: AppColors.primary),
                              useMaterial3: true,
                              textTheme: const TextTheme(),
                              scaffoldBackgroundColor: Colors.white,
                            ),
                            debugShowCheckedModeBanner: false,
                            locale: const Locale('ar'),
                            supportedLocales: const [Locale('ar')],
                            localizationsDelegates: const [
                              GlobalMaterialLocalizations.delegate,
                              GlobalWidgetsLocalizations.delegate,
                              GlobalCupertinoLocalizations.delegate,
                            ],
                            // The SAME router on every rebuild: a new one would restart
                            // at the launch-time route (login) on rotation.
                            routerConfig: AppRouter.routerFor(initialRoute),
                            // «كابتن أيوب» as a floating bubble over EVERY route while the
                            // call is minimized; `open_screen` from the call lands here.
                            builder: (context, child) => VoiceBubbleHost(
                              navigatorKey: parentKey,
                              onOpenScreen: (action) {
                                if (!AppRouter.hasRouter) return;
                                openManagerScreen(
                                  action,
                                  router: AppRouter.router,
                                  layout: context.read<LayoutCubit>(),
                                );
                              },
                              child: child ?? const SizedBox.shrink(),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}
