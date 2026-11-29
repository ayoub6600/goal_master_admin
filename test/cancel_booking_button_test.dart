import 'dart:async';

import 'package:dartz/dartz.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_master_admin/core/errors/failure.dart';
import 'package:goal_master_admin/features/booking/data/model/booking_details.dart';
import 'package:goal_master_admin/features/booking/data/model/cancel_booking_response.dart';
import 'package:goal_master_admin/features/booking/data/repo/booking_repo.dart';
import 'package:goal_master_admin/features/booking/presentation/manager/%20booking_details_cubit/booking_details_cubit.dart';
import 'package:goal_master_admin/features/booking/presentation/manager/cancel_booking_cubit/cancel_booking_cubit.dart';
import 'package:goal_master_admin/features/booking/presentation/view/widgets/cancel_booking_button.dart';
import 'package:oktoast/oktoast.dart';

/// Only the two calls the cancel button makes.
class _Repo implements BookingRepo {
  Completer<Either<Failure, CancelBookingResponse>> answer = Completer();
  int cancels = 0;
  int infos = 0;

  @override
  Future<Either<Failure, CancelBookingResponse>> cancelBooking(int id) {
    cancels++;
    return answer.future;
  }

  @override
  Future<Either<Failure, BookingDetails>> getBookingInfo(int id) async {
    infos++;
    return left(Failure(errMessage: 'not in this test'));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The spinner never settles: a few frames instead of pumpAndSettle.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 200));
  }
}

void main() {
  late _Repo repo;

  Widget app() => ScreenUtilInit(
        designSize: const Size(390, 844),
        builder: (_, __) => OKToast(
          child: MaterialApp(
            home: Directionality(
              textDirection: TextDirection.rtl,
              child: MultiBlocProvider(
                providers: [
                  BlocProvider(create: (_) => BookingDetailsCubit(repo, 7)),
                  BlocProvider(create: (_) => CancelBookingCubit(repo)),
                ],
                child: const Scaffold(body: Column(children: [Row(children: [CancelBookingButton(id: 7)])])),
              ),
            ),
          ),
        ),
      );

  Future<void> openSheet(WidgetTester tester) async {
    repo = _Repo(); // inside the test's fake-async zone, so its answer resumes on pump
    await tester.pumpWidget(app());
    await tester.tap(find.text('الغاء الحجز'));
    await settle(tester);
    expect(find.text('هل انت متأكد من الغاء الحجز؟'), findsOneWidget);
  }

  testWidgets('«تأكيد»: loading inside the sheet, one request for many taps', (tester) async {
    await openSheet(tester);
    await tester.tap(find.byKey(const ValueKey('cancel-booking-confirm')));
    await tester.pump();
    expect(find.byKey(const ValueKey('cancel-booking-loading')), findsOneWidget);
    expect(find.text('جاري الإلغاء…'), findsOneWidget);
    expect(find.byKey(const ValueKey('cancel-booking-confirm')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('cancel-booking-loading')), warnIfMissed: false);
    await tester.pump();
    expect(repo.cancels, 1);
    repo.answer.complete(right(CancelBookingResponse(status: true)));
    await settle(tester);
    expect(find.text('هل انت متأكد من الغاء الحجز؟'), findsNothing, reason: 'the sheet closes');
    expect(find.text('تم الغاء الحجز'), findsOneWidget, reason: 'the success toast shows');
    expect(repo.infos, 1, reason: 'the booking reloads');
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('a failure closes the sheet and shows the server message over everything', (tester) async {
    await openSheet(tester);
    await tester.tap(find.byKey(const ValueKey('cancel-booking-confirm')));
    await tester.pump();
    repo.answer.complete(left(Failure(errMessage: 'الحجز هذا مش تابع لملعبك')));
    await settle(tester);
    expect(find.text('هل انت متأكد من الغاء الحجز؟'), findsNothing, reason: 'the sheet closes');
    expect(find.text('الحجز هذا مش تابع لملعبك'), findsOneWidget);
    expect(find.text('الغاء الحجز'), findsOneWidget, reason: 'the button is back, ready for another try');
    await tester.pump(const Duration(seconds: 4));
  });
}
