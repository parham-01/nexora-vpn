import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

/// قفل اسکرول هنگام اتصال به سرور (اندروید، iOS، ویندوز، مک و لینوکس).
/// وقتی [locked] روشن است: کشیدن انگشت/ماوس، چرخ ماوس، تاچ‌پد و کلیدهای
/// جهت‌دار/PageUp/PageDown/Home/End هیچ لیستی را اسکرول نمی‌کنند؛ ولی لمس و کلیک
/// (مثلاً قطع اتصال) همچنان کار می‌کند.
class ScrollLock {
  static final ValueNotifier<bool> locked = ValueNotifier<bool>(false);

  /// تغییر امن: اگر وسط ساخت/حذف ویجت‌ها هستیم، تا پایان فریم صبر می‌کند.
  static void set(bool v) {
    if (locked.value == v) return;
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) => locked.value = v);
    } else {
      locked.value = v;
    }
  }
}

class _BlockVerticalDrag extends VerticalDragGestureRecognizer {}

class ScrollLockGuard extends StatelessWidget {
  final Widget child;
  const ScrollLockGuard({super.key, required this.child});

  static final Map<ShortcutActivator, Intent> _keys = <ShortcutActivator, Intent>{
    const SingleActivator(LogicalKeyboardKey.arrowUp): const DoNothingAndStopPropagationIntent(),
    const SingleActivator(LogicalKeyboardKey.arrowDown): const DoNothingAndStopPropagationIntent(),
    const SingleActivator(LogicalKeyboardKey.pageUp): const DoNothingAndStopPropagationIntent(),
    const SingleActivator(LogicalKeyboardKey.pageDown): const DoNothingAndStopPropagationIntent(),
    const SingleActivator(LogicalKeyboardKey.home): const DoNothingAndStopPropagationIntent(),
    const SingleActivator(LogicalKeyboardKey.end): const DoNothingAndStopPropagationIntent(),
  };

  // چرخ ماوس / اسکرول دو انگشتی: بالاترین لایه اولین ثبت‌کننده‌ی رویداد می‌شود و اسکرولِ زیرین رد می‌شود.
  static void _swallowSignal(PointerSignalEvent e) {
    if (e is PointerScrollEvent) {
      GestureBinding.instance.pointerSignalResolver.register(e, (_) {});
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: ScrollLock.locked,
      child: child,
      builder: (context, on, c) => Shortcuts(
        shortcuts: on ? _keys : const <ShortcutActivator, Intent>{},
        child: Stack(children: [
          Positioned.fill(child: c!),
          Positioned.fill(
            child: IgnorePointer(
              ignoring: !on,
              child: Listener(
                behavior: HitTestBehavior.translucent,
                onPointerSignal: _swallowSignal,
                child: RawGestureDetector(
                  behavior: HitTestBehavior.translucent,
                  gestures: <Type, GestureRecognizerFactory>{
                    _BlockVerticalDrag: GestureRecognizerFactoryWithHandlers<_BlockVerticalDrag>(
                      () => _BlockVerticalDrag(),
                      (_) {},
                    ),
                  },
                ),
              ),
            ),
          ),
        ]),
      ),
    );
  }
}
