import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:goal_master_admin/core/components/bottom_sheet/base_bottom_sheet.dart';
import 'package:goal_master_admin/core/components/button_app.dart';
import 'package:goal_master_admin/core/components/custom_failure_toast.dart';
import 'package:goal_master_admin/core/components/custom_success_toast.dart';
import 'package:goal_master_admin/core/styles/app_colors.dart';
import 'package:goal_master_admin/core/styles/app_text_styles.dart';
import 'package:goal_master_admin/core/styles/spaces.dart';
import 'package:goal_master_admin/features/booking/presentation/manager/%20booking_details_cubit/booking_details_cubit.dart';
import 'package:goal_master_admin/features/booking/presentation/manager/cancel_booking_cubit/cancel_booking_cubit.dart';

/// «الغاء الحجز» (or «رفض الحجز» while the booking waits for the venue) on a booking's details, and its
/// confirmation sheet. The sheet's «تأكيد» shows the request running and takes one tap; when the server answers the
/// sheet closes, then a toast (over everything) says what happened — the server's own `message` on a failure.
class CancelBookingButton extends StatelessWidget {
  const CancelBookingButton({
    super.key,
    required this.id,
    this.isApprovalFlow = false,
  });
  final int id;
  final bool isApprovalFlow;

  static const failedFallback = 'ما قدرناش نلغوا الحجز، حاول مرة ثانية';

  @override
  Widget build(BuildContext context) {
    return BlocConsumer<CancelBookingCubit, CancelBookingState>(
      listener: (context, state) {
        if (state is CancelBookingSuccess) {
          showCustomSuccessToast(state.message);
          context.read<BookingDetailsCubit>().getBookingInfo();
        } else if (state is CancelBookingFailure) {
          showCustomFailureToast(
            state.message.trim().isEmpty ? failedFallback : state.message,
          );
        }
      },
      builder: (context, state) {
        final loading = state is CancelBookingLoading;
        return Expanded(
          child: ButtonApp(
            text: loading
                ? (isApprovalFlow ? 'جاري رفض الحجز' : 'جاري الغاء الحجز')
                : (isApprovalFlow ? 'رفض الحجز' : 'الغاء الحجز'),
            textColor: Colors.white,
            backGround: AppColors.redcolor,
            onTap: loading
                ? null
                : () {
                    final cubit = context.read<CancelBookingCubit>();
                    baseBottomSheet(
                      title: isApprovalFlow ? 'رفض الحجز' : 'الغاء الحجز',
                      context: context,
                      child: CancelBookingConfirm(
                        cubit: cubit,
                        id: id,
                        isApprovalFlow: isApprovalFlow,
                      ),
                      hideNavBar: true,
                    );
                  },
          ),
        );
      },
    );
  }
}

/// The body of the confirmation sheet. Closes itself once the cancel request answered (success or failure); the
/// button's listener shows the toast.
class CancelBookingConfirm extends StatelessWidget {
  const CancelBookingConfirm({
    super.key,
    required this.cubit,
    required this.id,
    this.isApprovalFlow = false,
  });

  final CancelBookingCubit cubit;
  final int id;
  final bool isApprovalFlow;

  @override
  Widget build(BuildContext context) {
    return BlocConsumer<CancelBookingCubit, CancelBookingState>(
      bloc: cubit,
      listenWhen: (prev, next) =>
          prev is CancelBookingLoading &&
          (next is CancelBookingSuccess || next is CancelBookingFailure),
      listener: (sheetContext, state) {
        final route = ModalRoute.of(sheetContext);
        if (route != null && route.isActive) {
          Navigator.of(sheetContext).removeRoute(route);
        }
      },
      builder: (context, state) {
        final loading = state is CancelBookingLoading;
        return PopScope(
          // No closing the sheet half-way through the request.
          canPop: !loading,
          child: Column(
            children: [
              Text(
                isApprovalFlow
                    ? 'هل أنت متأكد من رفض هذا الحجز؟'
                    : 'هل انت متأكد من الغاء الحجز؟',
              ),
              HeightSpace(20.h),
              Row(
                children: [
                  Expanded(
                    child: Opacity(
                      opacity: loading ? .5 : 1,
                      child: ButtonApp(
                        backGround: AppColors.grey,
                        text: isApprovalFlow ? 'رجوع' : 'الغاء',
                        onTap: loading ? null : () => Navigator.pop(context),
                      ),
                    ),
                  ),
                  WidthSpace(20.w),
                  Expanded(
                    child: loading
                        ? _LoadingButton(
                            text: isApprovalFlow
                                ? 'جاري رفض الحجز'
                                : 'جاري الإلغاء…',
                          )
                        : ButtonApp(
                            key: const ValueKey('cancel-booking-confirm'),
                            text: isApprovalFlow ? 'رفض الحجز' : 'تأكيد',
                            backGround: AppColors.redcolor,
                            textColor: Colors.white,
                            onTap: () {
                              // One request: a second tap while it runs does nothing.
                              if (cubit.state is CancelBookingLoading) return;
                              cubit.cancelBooking(id);
                            },
                          ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

/// The red confirm button while the request runs: a spinner and «جاري الإلغاء…», not tappable.
class _LoadingButton extends StatelessWidget {
  const _LoadingButton({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: text,
      enabled: false,
      button: true,
      child: Container(
        key: const ValueKey('cancel-booking-loading'),
        width: double.infinity,
        padding: EdgeInsets.all(10.h),
        decoration: BoxDecoration(
          color: AppColors.redcolor.withValues(alpha: .75),
          borderRadius: BorderRadius.circular(12.r),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: Colors.white,
              ),
            ),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyles.font16Bold.copyWith(color: Colors.white),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
