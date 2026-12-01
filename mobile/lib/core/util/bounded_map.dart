/// Runs [fn] over [items] with at most [limit] calls in flight, returning results in input order.
///
/// Work proceeds in waves of [limit]. Before each wave [cancelled] is checked; once it returns true no further
/// wave starts and the function returns null (latest-wins cancellation of a stale search). An exception from [fn]
/// for one item is passed to [onItemError] and that item yields `null`; the other items still complete.
Future<List<R?>?> boundedMap<T, R>(
  List<T> items,
  int limit,
  Future<R> Function(T item) fn, {
  bool Function()? cancelled,
  void Function(T item, Object error, StackTrace stack)? onItemError,
}) async {
  assert(limit >= 1);
  final out = List<R?>.filled(items.length, null);
  for (var i = 0; i < items.length; i += limit) {
    if (cancelled?.call() ?? false) return null;
    final end = i + limit < items.length ? i + limit : items.length;
    await Future.wait([
      for (var k = i; k < end; k++)
        () async {
          try {
            out[k] = await fn(items[k]);
          } catch (e, st) {
            onItemError?.call(items[k], e, st);
          }
        }(),
    ]);
  }
  if (cancelled?.call() ?? false) return null;
  return out;
}
