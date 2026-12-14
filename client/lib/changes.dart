part of 'main.dart';

class _LiveChanges {
  Gateway? gateway;
  StreamSubscription<Json>? subscription;
  final pending = <Json>[];
  Timer? flush;
  DateTime? snapshot;
  bool ready = false, detailsBusy = false, detailsDirty = false;
  bool detailPaused = false;
  Timer? delayedRead;
  int selection = 0;
  void resetDetail() {
    selection++;
    detailPaused = detailsDirty = false;
    delayedRead?.cancel();
    delayedRead = null;
  }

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
    delayedRead?.cancel();
    delayedRead = null;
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
  Set<String>? marked,
}) {
  final seen = <dynamic>{};
  final all = [...added.toList().reversed, ...current];
  final result = all
      .where(
        (r) =>
            (marked == null || marked.contains(r['id'])) &&
            (r['seq'] ?? floor) >= floor &&
            seen.add(route ? (r['id'], r['flow']) : r['id']),
      )
      .toList();
  if (!route) {
    result.sort(
      (a, b) => (b['seq'] as int? ?? 0).compareTo(a['seq'] as int? ?? 0),
    );
  }
  return marked == null ? result.take(500).toList() : result;
}

// The cursor counts all messages, even after the service trims the oldest
// entries by size or count. Never stitch a gap into an apparently intact log.
Json mergeCaptureTimeline(Json prior, Json reply) {
  final row = reply['row'] as Json;
  final skip = reply['offset'] as int;
  final retained = reply['retained'] as int;
  final total = row['messageCount'] as int;
  final added = (row['messages'] as List).cast<Json>();
  if (row['id'] != prior['id'] ||
      skip < 0 ||
      retained < 0 ||
      retained > total ||
      added.length > retained ||
      skip + added.length != total) {
    throw const FormatException('流消息游标无效');
  }
  if (added.length == retained) return row;
  final old = (prior['messages'] as List).cast<Json>();
  final keep = retained - added.length;
  if (skip != prior['messageCount'] || old.length < keep) {
    throw const FormatException('流消息不连续');
  }
  return {
    ...row,
    'messages': <Json>[...old.skip(old.length - keep), ...added],
  };
}

extension _LiveFeed on _Desk {
  // A star identifies a live session, never a stored body. Re-read the same
  // device's summary pages when reconciling to honour expiration and clear.
  Future<List<Json>> captureSnapshot(Gateway g, int index, int key) async {
    final path = '${paths[index]}?pageSize=500';
    if (index != 4) return g.list(path);
    final remaining = Set.of(stars);
    final found = <Json>[];
    final visited = <String>{};
    for (int i = 1; remaining.isNotEmpty; i++) {
      final batch = await g.list(i == 1 ? path : '$path&page=$i');
      if (!mounted || g != api || key != generation || view != index) return [];
      for (final row in batch) {
        if (remaining.remove(row['id'])) found.add(row);
      }
      if (batch.length < 500) break;
      if (!visited.add(batch.last['id']) || i >= 200) {
        throw const FormatException('会话列表变化过快，无法完成星标检索，请刷新重试');
      }
    }
    return found;
  }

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
      if (item['kind'] == 'tls') {
        // TLS belongs to the connection, including all flows sharing it.
        // Accept only the diagnostic for an existing route, never its fields.
        final id = item['row']['id'], message = item['row']['tls'];
        if (id is int && message is String) tls[id] = message;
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
          : mergeChanges(
              rows,
              updated,
              floor,
              route: false,
              marked: view == 4 ? stars : null,
            );
      syncFilter(policy);
      if (view == 0 &&
          viewID.isNotEmpty &&
          (routed.isNotEmpty || tls.isNotEmpty)) {
        final next = _visibleRow(viewID);
        if (next != null) {
          detail = next;
          detailsVersion.value++;
        }
      } else if (detail['request'] != null &&
          (routed.isNotEmpty || tls.isNotEmpty)) {
        detailsVersion.value++;
      }
    });
    if (view > 0 &&
        viewID.isNotEmpty &&
        updated.any((row) => row['id'] == viewID)) {
      unawaited(updateLiveDetail());
    }
  }

  void setStreamPaused(bool paused) {
    if (feed.detailPaused == paused || viewID.isEmpty) return;
    update(() {
      feed.detailPaused = paused;
      detailsVersion.value++;
    });
    feed.delayedRead?.cancel();
    feed.delayedRead = null;
    if (!paused) {
      unawaited(updateLiveDetail());
    }
  }

  Future<void> updateLiveDetail() async {
    if (feed.detailPaused || viewID.isEmpty || _visibleRow(viewID) == null) {
      return;
    }
    if (feed.detailsBusy) {
      feed.detailsDirty = true;
      return;
    }
    final stream = view == 2 || view == 3;
    final incremental =
        stream &&
        !remote &&
        status['timeline'] == true &&
        detail['messages'] is List &&
        detail['messageCount'] is int;
    // Older engines only have a full snapshot. Coalesce their refreshes too.
    if (stream && feed.delayedRead != null) {
      feed.detailsDirty = true;
      return;
    }
    if (stream) {
      feed.delayedRead = Timer(
        Duration(milliseconds: incremental ? 230 : 420),
        () {
          feed.delayedRead = null;
          if (mounted && feed.detailsDirty && !feed.detailsBusy) {
            unawaited(updateLiveDetail());
          }
        },
      );
    }
    feed.detailsDirty = false;
    final id = viewID, key = generation, selection = feed.selection;
    final prior = detail;
    feed.detailsBusy = true;
    try {
      final Json next;
      if (incremental) {
        final query = Uri(
          queryParameters: {
            'kind': view == 2 ? 'ws' : 'stream',
            'id': id,
            'after': '${prior['messageCount']}',
          },
        ).query;
        final Json reply = await api.read('/flowlens/timeline?$query');
        next = mergeCaptureTimeline(prior, reply);
      } else {
        next = await api.read('${paths[view]}/$id');
      }
      if (!mounted ||
          feed.detailPaused ||
          feed.selection != selection ||
          id != viewID ||
          key != generation ||
          stream &&
              (next['messageCount'] ?? 0) < (detail['messageCount'] ?? 0) ||
          _visibleRow(id) == null) {
        return;
      }
      update(() {
        detail = next;
        syncFilter(policy);
        detailsVersion.value++;
      });
    } catch (_) {
      if (feed.selection == selection) feed.snapshot = null;
    } finally {
      feed.detailsBusy = false;
      if (mounted &&
          feed.detailsDirty &&
          feed.delayedRead == null &&
          feed.gateway == api &&
          page == 0 &&
          view > 0 &&
          viewID.isNotEmpty) {
        unawaited(updateLiveDetail());
      }
    }
  }
}
