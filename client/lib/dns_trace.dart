part of 'main.dart';

class _DnsTestResult extends StatelessWidget {
  const _DnsTestResult(this.data);
  final Json data;

  @override
  Widget build(BuildContext context) {
    final addresses = _strings(data['answers']);
    final steps = _maps(data['trace']);
    final source = switch (data['source']) {
      'hosts' => '本机 Hosts',
      'system' => '系统解析器',
      'mihomo' => 'Mihomo DNS',
      _ => '当前解析器',
    };
    final elapsed = data['elapsedMs'] == 0 ? '< 1' : '${data['elapsedMs']}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        divider,
        space,
        SelectableText(
          data['domain'],
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 4),
        Text(
          '$source  ·  $elapsed ms  ·  ${addresses.length} 个地址',
          style: compact.copyWith(color: mint),
        ),
        if (data['issue'] != null) ...[
          space,
          Text(data['issue'], style: const TextStyle(color: red)),
        ],
        for (final ipv6 in [false, true])
          if (addresses.any((ip) => ip.contains(':') == ipv6)) ...[
            space,
            Text(ipv6 ? 'IPv6' : 'IPv4', style: compact),
            SelectableText(
              addresses.where((ip) => ip.contains(':') == ipv6).join('\n'),
              style: mono,
            ),
          ],
        if (steps.isNotEmpty)
          _DnsSteps(steps)
        else if (data['source'] != null) ...[
          space,
          Text(
            data['source'] == 'hosts'
                ? '命中 Hosts，本次未向上游发送查询。'
                : '本次未取得独立的上游记录，可能与其他查询共用结果。',
            style: compact,
          ),
        ],
      ],
    );
  }
}

class _DnsSteps extends StatelessWidget {
  const _DnsSteps(this.steps);
  final List<Json> steps;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final step in steps)
        Padding(padding: const EdgeInsets.only(top: 10), child: _step(step)),
    ],
  );

  Widget _step(Json step) {
    final cached = step['cached'] == true;
    final time = step['ms'] as num? ?? 0;
    final outcome = switch (step['outcome']) {
      'ok' => '已返回地址',
      'empty' => '无此类记录',
      'nxdomain' => '域名不存在',
      _ => '解析失败',
    };
    final color = switch (step['outcome']) {
      'ok' => mint,
      'empty' => muted,
      _ => red,
    };
    final server = cached ? '命中缓存' : (step['server'] ?? '未取得应答服务器');
    return Container(
      decoration: BoxDecoration(
        color: ink,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: line),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 10,
            runSpacing: 5,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                step['type'],
                style: compact.copyWith(
                  color: cyan,
                  fontWeight: FontWeight.bold,
                ),
              ),
              Text(outcome, style: compact.copyWith(color: color)),
              if (!cached)
                Text(
                  time < 0.1 ? '< 0.1 ms' : '${time.toStringAsFixed(1)} ms',
                  style: compact,
                ),
              if (step['ttl'] != null)
                Text('TTL ${step['ttl']} 秒', style: compact),
            ],
          ),
          const SizedBox(height: 5),
          SelectableText(
            server,
            style: mono.copyWith(color: cached ? muted : white),
          ),
        ],
      ),
    );
  }
}
