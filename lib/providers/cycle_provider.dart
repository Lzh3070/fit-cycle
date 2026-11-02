import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:intl/intl.dart';
import '../models/cycle_model.dart';
import '../services/widget_service.dart';

class CycleProvider extends ChangeNotifier {
  static const String _storageKey = 'workout_cycle_data_v1';

  WorkoutCycle? _cycle;
  bool _isLoading = true;

  WorkoutCycle? get cycle => _cycle;
  bool get isLoading => _isLoading;
  bool get hasCycle => _cycle != null && _cycle!.days.isNotEmpty;

  String get todayDateString => DateFormat('yyyy-MM-dd').format(DateTime.now());

  bool get isTodayCompleted {
    if (_cycle == null) return false;
    return _cycle!.isTodayCompleted(todayDateString);
  }

  CycleProvider() {
    loadCycle();
  }

  Future<void> _persistCycle() async {
    if (_cycle == null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_storageKey, _cycle!.toJson());
    } catch (e) {
      debugPrint('Failed to persist cycle: $e');
    }
  }

  Future<void> loadCycle() async {
    _isLoading = true;
    notifyListeners();

    try {
      final prefs = await SharedPreferences.getInstance();
      final jsonStr = prefs.getString(_storageKey);
      if (jsonStr != null && jsonStr.isNotEmpty) {
        _cycle = WorkoutCycle.fromJson(jsonStr);

        // 次日 0 点自动轮转与自动打卡推进处理
        if (_cycle != null && _cycle!.days.isNotEmpty) {
          await checkRollover(silent: true);
        }
      }
    } catch (e) {
      debugPrint('Failed to load cycle: $e');
    } finally {
      _isLoading = false;
      notifyListeners();
      WidgetService.updateWidget(_cycle);
    }
  }

  /// 检查跨天自动轮转及自动补记打卡
  Future<bool> checkRollover({bool silent = false}) async {
    if (_cycle == null || _cycle!.days.isEmpty) return false;

    final today = DateTime.now();
    final todayDateOnly = DateTime(today.year, today.month, today.day);
    final todayStr = DateFormat('yyyy-MM-dd').format(todayDateOnly);

    if (_cycle!.lastActiveDate == null) {
      _cycle!.lastActiveDate = todayStr;
      await _persistCycle();
      return false;
    }

    try {
      final lastDateParsed = DateFormat('yyyy-MM-dd').parse(_cycle!.lastActiveDate!);
      final lastDateOnly = DateTime(lastDateParsed.year, lastDateParsed.month, lastDateParsed.day);
      final deltaDays = todayDateOnly.difference(lastDateOnly).inDays;

      if (deltaDays <= 0) {
        return false;
      }

      bool stateChanged = false;

      if (_cycle!.autoAdvance) {
        // 开启自动轮转：按自然日差推进，并为自动跳过的过去天数自动补上已打卡记录
        final int startIndex = _cycle!.currentIndex;
        for (int i = 0; i < deltaDays; i++) {
          final pastDate = lastDateOnly.add(Duration(days: i));
          final pastDateStr = DateFormat('yyyy-MM-dd').format(pastDate);
          final pastIndex = (startIndex + i) % _cycle!.days.length;
          final pastPlan = _cycle!.days[pastIndex];

          final alreadyCompleted = _cycle!.history.any((r) => r.date == pastDateStr);
          if (!alreadyCompleted) {
            final autoRecord = WorkoutRecord(
              date: pastDateStr,
              title: pastPlan.title,
              isRest: pastPlan.isRest,
              dayIndex: pastIndex,
            );
            _cycle!.history.add(autoRecord);
            _cycle!.lastCompletedDate = pastDateStr;
            stateChanged = true;
          }
        }

        if (stateChanged) {
          _cycle!.history.sort((a, b) => b.date.compareTo(a.date));
        }

        _cycle!.currentIndex = (startIndex + deltaDays) % _cycle!.days.length;
        _cycle!.lastActiveDate = todayStr;
        stateChanged = true;
      } else {
        // 未开启自动轮转（手动模式）：
        if (_cycle!.lastCompletedDate == _cycle!.lastActiveDate) {
          _cycle!.currentIndex = (_cycle!.currentIndex + 1) % _cycle!.days.length;
          _cycle!.lastActiveDate = todayStr;
          stateChanged = true;
        } else {
          _cycle!.lastActiveDate = todayStr;
          stateChanged = true;
        }
      }

      if (stateChanged) {
        await _persistCycle();
        if (!silent) {
          notifyListeners();
        }
        await WidgetService.updateWidget(_cycle);
        return true;
      }
    } catch (e) {
      debugPrint('Error in checkRollover: $e');
      _cycle!.lastActiveDate = todayStr;
      await _persistCycle();
    }

    return false;
  }

  Future<void> saveCycle(WorkoutCycle newCycle) async {
    newCycle.lastActiveDate ??= todayDateString;
    _cycle = newCycle;
    notifyListeners();

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_storageKey, newCycle.toJson());
      await WidgetService.updateWidget(_cycle);
    } catch (e) {
      debugPrint('Failed to save cycle: $e');
    }
  }

  Future<void> toggleAutoAdvance(bool value) async {
    if (_cycle == null) return;
    _cycle!.autoAdvance = value;
    _cycle!.lastActiveDate = todayDateString;
    await saveCycle(_cycle!);
  }

  Future<void> completeToday() async {
    if (_cycle == null || _cycle!.days.isEmpty) return;

    final current = _cycle!.currentDay;
    if (current == null) return;

    final record = WorkoutRecord(
      date: todayDateString,
      title: current.title,
      isRest: current.isRest,
      dayIndex: _cycle!.currentIndex,
    );

    _cycle!.history.insert(0, record);
    _cycle!.lastCompletedDate = todayDateString;
    _cycle!.lastActiveDate = todayDateString;

    await saveCycle(_cycle!);
  }

  Future<void> undoToday() async {
    if (_cycle == null || _cycle!.days.isEmpty) return;

    if (_cycle!.history.isNotEmpty && _cycle!.history.first.date == todayDateString) {
      _cycle!.history.removeAt(0);
    }

    _cycle!.lastCompletedDate = null;
    await saveCycle(_cycle!);
  }

  /// 为过去特定日期手动补记打卡
  Future<void> recordPastDay({
    required String dateStr,
    required String title,
    required bool isRest,
    int? dayIndex,
  }) async {
    if (_cycle == null || _cycle!.days.isEmpty) return;

    _cycle!.history.removeWhere((r) => r.date == dateStr);

    final record = WorkoutRecord(
      date: dateStr,
      title: title,
      isRest: isRest,
      dayIndex: dayIndex ?? 0,
    );

    _cycle!.history.add(record);
    _cycle!.history.sort((a, b) => b.date.compareTo(a.date));

    if (_cycle!.lastCompletedDate == null || dateStr.compareTo(_cycle!.lastCompletedDate!) > 0) {
      _cycle!.lastCompletedDate = dateStr;
    }

    await saveCycle(_cycle!);
  }

  /// 撤销特定日期的打卡记录
  Future<void> removeRecordForDate(String dateStr) async {
    if (_cycle == null) return;

    _cycle!.history.removeWhere((r) => r.date == dateStr);
    if (_cycle!.lastCompletedDate == dateStr) {
      _cycle!.lastCompletedDate = _cycle!.history.isNotEmpty ? _cycle!.history.first.date : null;
    }

    await saveCycle(_cycle!);
  }

  Future<void> jumpToDay(int index) async {
    if (_cycle == null || index < 0 || index >= _cycle!.days.length) return;
    _cycle!.currentIndex = index;
    _cycle!.lastActiveDate = todayDateString;
    _cycle!.lastCompletedDate = null;
    await saveCycle(_cycle!);
  }

  Future<void> postponeDay() async {
    if (_cycle != null) {
      final tomorrow = DateTime.now().add(const Duration(days: 1));
      _cycle!.lastActiveDate = DateFormat('yyyy-MM-dd').format(tomorrow);
      await saveCycle(_cycle!);
    } else {
      await WidgetService.updateWidget(_cycle);
      notifyListeners();
    }
  }

  Future<void> clearCycle() async {
    _cycle = null;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_storageKey);
    await WidgetService.updateWidget(null);
  }
}
