import '../../story_player/script.dart';
/// 剧情引擎执行观察者：供离线试播服务与导出后端记录精确的执行轨迹。
///
/// 所有回调均为可选；默认空实现，不改变 [StoryEngine] 的任何调度或输出行为。
/// [StoryEngine] 在每条指令开始/返回、对白变化与分支到达时调用对应方法。
abstract class StoryEngineObserver {
  /// 指令开始执行。[commandIndex] 为脚本中的 0 起始索引；[timeMs] 为逻辑时钟毫秒；
  /// [reentryCount] 为该指令在重建重放中的第几次进入（从 1 开始）。
  void onCommandStart(
    int commandIndex,
    StoryCommand command,
    double timeMs,
    int reentryCount,
  ) {}

  /// 指令执行返回。[blocking] 为 true 表示该指令令引擎阻塞等待（如对白）。
  void onCommandReturn(
    int commandIndex,
    StoryCommand command,
    double timeMs,
    bool blocking,
    int reentryCount,
  ) {}

  /// 指令被跳过（如未知标签或重建期免执行）。[reason] 为机器可读的简短原因。
  void onCommandSkipped(
    int commandIndex,
    StoryCommand command,
    double timeMs,
    String reason,
  ) {}

  /// 对白文本更新（已完成博士称呼与变量替换）。
  void onDialogueChanged(
    int commandIndex,
    String speaker,
    String text,
    double timeMs,
  ) {}

  /// 到达分支节点；[choices] 为选项值列表，[chosenValue] 在做出选择时非空。
  void onDecisionReached(
    int commandIndex,
    List<String> choices,
    String? chosenValue,
    double timeMs,
  ) {}
}
