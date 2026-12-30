import 'package:flutter/foundation.dart';

enum DesktopRepeat {
  once('仅一次'),
  interval('按间隔'),
  daily('每天'),
  weekdays('工作日'),
  weekly('每周');

  const DesktopRepeat(this.label);
  final String label;
}

enum DesktopDestination {
  current('继续指定会话'),
  fresh('在固定会话中重置上下文'),
  separate('每次新建会话');

  const DesktopDestination(this.label);
  final String label;
}

String desktopDate(DateTime date) {
  final local = date.toLocal();
  return '${local.year}-${_two(local.month)}-${_two(local.day)} ${desktopTime(local)}';
}

String _two(int value) => value.toString().padLeft(2, '0');
String desktopTime(DateTime date) => '${_two(date.hour)}:${_two(date.minute)}';
const desktopWeekdays = ['一', '二', '三', '四', '五', '六', '日'];

/// Dates on disk are instants. Fixed times are recomputed in the Mac's
/// local calendar (including daylight saving), intervals are elapsed time.
@immutable
class DesktopTiming {
  final DesktopRepeat repeat;
  final DateTime start;
  final int minutes;
  final Set<int> weekdays;

  const DesktopTiming({
    required this.repeat,
    required this.start,
    this.minutes = 60,
    this.weekdays = const {},
  });

  void validate() {
    if (repeat == DesktopRepeat.interval && (minutes < 1 || minutes > 525600)) {
      throw const FormatException('间隔需在 1 分钟到 365 天之间');
    }
    if (repeat == DesktopRepeat.weekly &&
        (weekdays.isEmpty || weekdays.any((v) => v < 1 || v > 7))) {
      throw const FormatException('请至少选择一周中的一天');
    }
  }

  DateTime? after(DateTime now) {
    validate();
    final local = start.toLocal();
    if (repeat == DesktopRepeat.once) return local.isAfter(now) ? local : null;
    if (repeat == DesktopRepeat.interval) {
      if (local.isAfter(now)) return local;
      final step = Duration(minutes: minutes);
      final count =
          now.difference(local).inMicroseconds ~/ step.inMicroseconds + 1;
      return local.add(step * count);
    }
    final since = now.isAfter(local) ? now.toLocal() : local;
    for (var i = 0; i <= 7; i++) {
      final candidate = DateTime(
        since.year,
        since.month,
        since.day + i,
        local.hour,
        local.minute,
      );
      if (candidate.isBefore(local) || !candidate.isAfter(now)) continue;
      if (repeat == DesktopRepeat.weekly &&
          !weekdays.contains(candidate.weekday)) {
        continue;
      }
      if (repeat == DesktopRepeat.weekdays &&
          candidate.weekday > DateTime.friday) {
        continue;
      }
      return candidate;
    }
    throw StateError('无法计算下次运行时间');
  }

  String get label => switch (repeat) {
    DesktopRepeat.once => desktopDate(start),
    DesktopRepeat.interval => '每 $minutes 分钟',
    DesktopRepeat.weekly =>
      '周${(weekdays.toList()..sort()).map((v) => desktopWeekdays[v - 1]).join('、')} ${desktopTime(start.toLocal())}',
    _ => '${repeat.label} ${desktopTime(start.toLocal())}',
  };

  Map<String, dynamic> toJson() => {
    'repeat': repeat.name,
    'start': start.millisecondsSinceEpoch,
    'minutes': minutes,
    'weekdays': weekdays.toList(),
  };
  factory DesktopTiming.fromJson(Map data) {
    final timing = DesktopTiming(
      repeat: DesktopRepeat.values.byName(data['repeat'] as String),
      start: DateTime.fromMillisecondsSinceEpoch(data['start'] as int),
      minutes: data['minutes'] as int? ?? 60,
      weekdays: Set<int>.from(data['weekdays'] as List? ?? const []),
    );
    timing.validate();
    return timing;
  }
}

enum DesktopRunStatus {
  running('运行中'),
  queued('已排队'),
  succeeded('已完成'),
  failed('失败'),
  cancelled('已取消');

  const DesktopRunStatus(this.label);
  final String label;
  bool get pending => this == running || this == queued;
}

@immutable
class DesktopScheduleRun {
  const DesktopScheduleRun({
    required this.id,
    required this.started,
    required this.status,
    this.conversationId,
    this.detail,
  });
  final String id;
  final DateTime started;
  final DesktopRunStatus status;
  final String? conversationId;
  final String? detail;
  DesktopScheduleRun update(
    DesktopRunStatus state, {
    String? conversationId,
    String? detail,
  }) => DesktopScheduleRun(
    id: id,
    started: started,
    status: state,
    conversationId: conversationId ?? this.conversationId,
    detail: detail,
  );
  Map<String, dynamic> toJson() => {
    'id': id,
    'started': started.millisecondsSinceEpoch,
    'status': status.name,
    'thread': conversationId,
    'detail': detail,
  };
  factory DesktopScheduleRun.fromJson(Map raw) => DesktopScheduleRun(
    id: raw['id'] as String,
    started: DateTime.fromMillisecondsSinceEpoch(raw['started'] as int),
    status: DesktopRunStatus.values.byName(raw['status'] as String),
    conversationId: raw['thread'] as String?,
    detail: raw['detail'] as String?,
  );
}

@immutable
class DesktopSchedule {
  const DesktopSchedule({
    required this.id,
    required this.title,
    required this.prompt,
    required this.cwd,
    required this.presetId,
    required this.timing,
    required this.destination,
    this.threadId,
    this.modelId,
    this.worktree = false,
    this.enabled = true,
    this.next,
    this.runs = const [],
    this.createdFrom,
  });

  final String id;
  final String title;
  final String prompt;
  final String cwd;
  final String presetId;
  final String? modelId;
  final DesktopTiming timing;
  final DesktopDestination destination;
  final String? threadId;
  final bool worktree;
  final bool enabled;
  final DateTime? next;
  final List<DesktopScheduleRun> runs;
  final String? createdFrom;
  DesktopScheduleRun? get latest => runs.firstOrNull;
  bool get pending => latest?.status.pending == true;

  void validate() {
    if (id.isEmpty || title.trim().isEmpty || prompt.trim().isEmpty) {
      throw const FormatException('请填写任务名称和提示词');
    }
    if (presetId.isEmpty) throw const FormatException('请先选择提供商');
    if (cwd.isEmpty
        ? destination != DesktopDestination.separate || worktree
        : !cwd.startsWith('/')) {
      throw const FormatException('请选择有效的项目目录');
    }
    if (destination != DesktopDestination.separate &&
        (threadId == null || worktree)) {
      throw const FormatException('请指定已有会话，独立工作树只能和新会话一起用');
    }
    timing.validate();
  }

  DesktopSchedule scheduled({
    required DateTime? next,
    List<DesktopScheduleRun>? runs,
  }) => DesktopSchedule(
    id: id,
    title: title,
    prompt: prompt,
    cwd: cwd,
    presetId: presetId,
    modelId: modelId,
    timing: timing,
    destination: destination,
    threadId: threadId,
    worktree: worktree,
    enabled: next != null,
    next: next,
    runs: runs ?? this.runs,
    createdFrom: createdFrom,
  );
  DesktopSchedule record(DesktopScheduleRun run) => scheduled(
    next: next,
    runs: [run, ...runs.where((v) => v.id != run.id).take(19)],
  );
  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'prompt': prompt,
    'cwd': cwd,
    'preset': presetId,
    'model': modelId,
    'timing': timing.toJson(),
    'destination': destination.name,
    'thread': threadId,
    'worktree': worktree,
    'enabled': enabled,
    'next': next?.millisecondsSinceEpoch,
    'runs': runs.map((r) => r.toJson()).toList(),
    'createdFrom': createdFrom,
  };
  factory DesktopSchedule.fromJson(Map<String, dynamic> data) {
    final schedule = DesktopSchedule(
      id: data['id'] as String,
      title: data['title'] as String,
      prompt: data['prompt'] as String,
      cwd: data['cwd'] as String,
      presetId: data['preset'] as String,
      modelId: data['model'] as String?,
      timing: DesktopTiming.fromJson(data['timing'] as Map),
      destination: DesktopDestination.values.byName(
        data['destination'] as String,
      ),
      threadId: data['thread'] as String?,
      worktree: data['worktree'] == true,
      enabled: data['enabled'] == true,
      next: data['next'] == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(data['next'] as int),
      runs: (data['runs'] as List? ?? [])
          .whereType<Map>()
          .map(DesktopScheduleRun.fromJson)
          .toList(),
      createdFrom: data['createdFrom'] as String?,
    );
    schedule.validate();
    return schedule;
  }
}
