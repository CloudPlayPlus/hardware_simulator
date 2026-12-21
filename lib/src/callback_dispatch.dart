// 单监听器直接投递。多个监听器以本次事件开始时的顺序为准，
// 回调中的注册与注销从下一次事件生效。
void dispatchPair<A, B>(List<void Function(A, B)> listeners, A a, B b) {
  if (listeners.isEmpty) return;
  if (listeners.length == 1) {
    listeners.first(a, b);
    return;
  }
  for (final listener in listeners.toList(growable: false)) {
    listener(a, b);
  }
}
