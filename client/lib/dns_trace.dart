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
          style: context.fl.compact.copyWith(color: context.fl.primary),
        ),
        if (data['issue'] != null) ...[
          space,
          Text(data['issue'], style: TextStyle(color: context.fl.danger)),
        ],
        for (final ipv6 in [false, true])
          if (addresses.any((ip) => ip.contains(':') == ipv6)) ...[
            space,
            Text(ipv6 ? 'IPv6' : 'IPv4', style: context.fl.compact),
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
            style: context.fl.compact,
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
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: _step(context, step),
        ),
    ],
  );

  Widget _step(BuildContext context, Json step) {
    final cached = step['cached'] == true;
    final time = step['ms'] as num? ?? 0;
    final outcome = switch (step['outcome']) {
      'ok' => '已返回地址',
      'empty' => '无此类记录',
      'nxdomain' => '域名不存在',
      _ => '解析失败',
    };
    final color = switch (step['outcome']) {
      'ok' => context.fl.primary,
      'empty' => context.fl.muted,
      _ => context.fl.danger,
    };
    final server = cached ? '命中缓存' : (step['server'] ?? '未取得应答服务器');
    return Container(
      decoration: BoxDecoration(
        color: context.fl.canvas,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: context.fl.border),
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
                style: context.fl.compact.copyWith(
                  color: context.fl.secondary,
                  fontWeight: FontWeight.bold,
                ),
              ),
              Text(outcome, style: context.fl.compact.copyWith(color: color)),
              if (!cached)
                Text(
                  time < 0.1 ? '< 0.1 ms' : '${time.toStringAsFixed(1)} ms',
                  style: context.fl.compact,
                ),
              if (step['ttl'] != null)
                Text('TTL ${step['ttl']} 秒', style: context.fl.compact),
            ],
          ),
          const SizedBox(height: 5),
          SelectableText(
            server,
            style: mono.copyWith(
              color: cached ? context.fl.muted : context.fl.text,
            ),
          ),
        ],
      ),
    );
  }
}
