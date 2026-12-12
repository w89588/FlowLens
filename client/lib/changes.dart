part of 'main.dart';

class _LiveChanges {
  Gateway? gateway;
  StreamSubscription<Json>? subscription;
  final pending = <Json>[];
  Timer? flush;
  DateTime? snapshot;
  bool ready = false, detailsBusy = false, detailsDirty = false;
  bool get reconcile =>
      !ready ||
      snapshot == null ||
      DateTime.now().difference(snapshot!) > const Duration(seconds: 30);
  void stop() {
    gateway = null;
    unawaited(subscription?.cancel());
    subscription = null;
    flush?.cancel();
    flush = null;
    snapshot = null;
    detailsDirty = false;
    pending.clear();
    ready = false;
  }
}

List<Json> mergeChanges(
  List<Json> current,
  Iterable<Json> added,
  int floor, {
  required bool route,
}) {
  final seen = <dynamic>{};
  final all = [...added.toList().reversed, ...current];
  final result = all
      .where(
        (r) =>
            (r['seq'] ?? floor) >= floor &&
            seen.add(route ? (r['id'], r['flow']) : r['id']),
      )
      .toList();
  if (!route) {
    result.sort(
      (a, b) => (b['seq'] as int? ?? 0).compareTo(a['seq'] as int? ?? 0),
    );
  }
  return result.take(500).toList();
}

extension _LiveFeed on _Desk {
  void connectChanges() {
    if (!widget.captureOnly || status['changes'] != true || page != 0) {
      if (feed.gateway != null) feed.stop();
      return;
    }
    if (api == feed.gateway) return;
    feed.stop();
    final g = api;
    feed.gateway = g;
    void offline() {
      if (mounted && feed.gateway == g) {
        feed.stop();
      }
    }

    feed.subscription = g.liveEvents().listen(
      (event) {
        if (!mounted || api != g || feed.gateway != g) return;
        switch (event['kind']) {
          case 'heartbeat':
            return;
          case 'ready':
            feed.ready = true;
            feed.snapshot = null;
          case 'reset':
            feed.snapshot = null;
        }
        if (feed.pending.length > 800) {
          feed.pending.clear();
          feed.snapshot = null;
        }
        feed.pending.add(event);
        feed.flush ??= Timer(const Duration(milliseconds: 130), applyChanges);
      },
      onError: (Object _) => offline(),
      onDone: offline,
      cancelOnError: true,
    );
  }

  void applyChanges() {
    feed.flush = null;
    if (!mounted || page != 0 || api != feed.gateway) return;
    if (refreshing) {
      feed.flush = Timer(const Duration(milliseconds: 180), applyChanges);
      return;
    }
    final changes = feed.pending.toList();
    feed.pending.clear();
    if (feed.reconcile ||
        changes.any(
          (x) => const {'pause', 'ready', 'reset'}.contains(x['kind']),
        )) {
      unawaited(refresh(force: true));
      return;
    }
    final kind = ['route', 'http', 'ws', 'stream', 'http'][view];
    final updated = <Json>[], routed = <Json>[];
    final tls = <int, String>{};
    int floor = 0;
    for (final item in changes) {
      if (item['row'] is! Json) continue;
      if (item['kind'] == 'tls' && !remote) {
        tls[item['row']['id']] = item['row']['tls'];
      }
      if (item['kind'] == 'route') routed.add(item['row']);
      if (item['kind'] == kind) {
        updated.add(item['row']);
        final int seq = item['floor'] ?? 0;
        if (seq > floor) floor = seq;
      }
    }
    if (updated.isEmpty && routed.isEmpty && tls.isEmpty) return;
    update(() {
      if (routed.isNotEmpty) {
        routes = mergeChanges(routes, routed, 0, route: true);
      }
      if (tls.isNotEmpty) {
        routes = [
          for (final row in routes)
            if (tls.containsKey(row['id']))
              <String, dynamic>{...row, 'tls': tls[row['id']]}
            else
              row,
        ];
      }
      if (tls.isNotEmpty || routed.isNotEmpty) {
        routeByFlow = {
          for (final r in routes.reversed)
            if (r['flow'] != null) r['flow']: r,
        };
      }
      rows = view == 0
          ? routes
          : mergeChanges(rows, updated, floor, route: false);
      syncFilter(policy);
      if (view == 0 &&
          viewID.isNotEmpty &&
          (routed.isNotEmpty || tls.isNotEmpty)) {
        final next = _visibleRow(viewID);
        if (next != null) {
          detail = next;
          detailsVersion.value++;
        }
      }
    });
    if (view > 0 &&
        viewID.isNotEmpty &&
        updated.any((row) => row['id'] == viewID)) {
      unawaited(updateLiveDetail());
    }
  }

  Future<void> updateLiveDetail() async {
    if (feed.detailsBusy) {
      feed.detailsDirty = true;
      return;
    }
    feed.detailsDirty = false;
    final id = viewID, key = generation;
    feed.detailsBusy = true;
    try {
      final Json next = await api.read('${paths[view]}/$id');
      if (!mounted ||
          id != viewID ||
          key != generation ||
          _visibleRow(id) == null) {
        return;
      }
      update(() {
        detail = next;
        syncFilter(policy);
        detailsVersion.value++;
      });
    } catch (_) {
      feed.snapshot = null;
    } finally {
      feed.detailsBusy = false;
      if (mounted &&
          feed.detailsDirty &&
          feed.gateway == api &&
          page == 0 &&
          view > 0 &&
          viewID.isNotEmpty) {
        unawaited(updateLiveDetail());
      }
    }
  }
}
