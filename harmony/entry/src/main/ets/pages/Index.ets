import { call, Connection, Dashboard, domains, Group, Library, Profile, Session, Scope, Status, traffic } from './Core';

const INK = '#132C42';
const MUTED = '#536B80';
const BLUE = '#1262CE';
const PALE = '#E8F1FF';
const BG = '#F2F6FA';
const WHITE = '#FFFFFF';
const RED = '#BD3546';

@Entry
@Component
struct Index {
  @State status: Status | undefined = undefined;
  @State dashboard: Dashboard | undefined = undefined;
  @State library: Library | undefined = undefined;
  @State nodes: Record<string, Group> = {};
  @State sessions: Session[] = [];
  @State page: number = 0;
  @State error: string = '';
  @State busy: boolean = false;
  @State draftPort: string = '';
  @State target: string = '';
  @State title: string = '';
  @State source: string = '';
  @State subscription: boolean = false;
  @State editing: boolean = false;
  @State selected: string = '';
  @State note: string = '';
  private timer: number = -1;
  private polling: boolean = false;
  private generation: number = 0;
  private scroller: Scroller = new Scroller();

  aboutToAppear(): void {
    this.start();
  }

  onPageShow(): void {
    if (this.timer < 0) this.timer = setInterval(() => this.poll(), 2000);
  }

  onPageHide(): void {
    clearInterval(this.timer);
    this.timer = -1;
  }

  aboutToDisappear(): void {
    this.onPageHide();
    this.generation++;
  }

  async start(): Promise<void> {
    if (this.busy) return;
    this.busy = true;
    try {
      this.error = '';
      this.status = await call<Status>('init', this.getUIContext().getHostContext()!.filesDir);
      this.draftPort = this.status.preferredPort.toString();
      this.target = this.status.capture.hosts?.join(' ') ?? '';
      await this.load(++this.generation);
    } catch (e) {
      this.error = (e as Error).message || '内核启动失败，请重新启动应用';
    } finally {
      this.busy = false;
    }
  }

  async load(id: number): Promise<void> {
    const state = await call<Status>('status');
    if (id !== this.generation) return;
    this.status = state;
    if (this.page === 0) {
      const data = await call<Dashboard>('dashboard');
      if (id === this.generation) this.dashboard = data;
    } else if (this.page === 1) {
      const profiles = await call<Library>('profiles');
      const groups = await call<Record<string, Group>>('nodes');
      if (id === this.generation) {
        this.library = profiles;
        this.nodes = groups;
      }
    } else {
      const rows = await call<Session[]>('sessions');
      if (id === this.generation) this.sessions = rows ?? [];
    }
  }

  async poll(): Promise<void> {
    if (this.polling || this.busy || !this.status || this.page === 1 || this.error) return;
    this.polling = true;
    const id = this.generation;
    try {
      await this.load(id);
    } catch (e) {
      if (id === this.generation) this.error = '刷新失败，请重试';
    } finally {
      this.polling = false;
    }
  }

  async run(action: string = '', payload: string = '{}', feedback: string = ''): Promise<void> {
    if (this.busy) return;
    this.busy = true;
    const id = ++this.generation;
    try {
      this.error = '';
      this.note = '';
      if (action) await call<void>(action, payload);
      if (action === 'clear') {
        this.dashboard = undefined;
        this.selected = '';
      }
      if (action === 'library' && this.editing) {
        this.source = '';
        this.title = '';
        this.editing = false;
      }
      this.note = feedback;
      await this.load(id);
    } catch (e) {
      this.error = (e as Error).message || '内核操作失败，请重试';
    } finally {
      this.busy = false;
    }
  }

  toggle(): void {
    if (this.status?.port) {
      this.run('stop');
    } else {
      this.run('start', JSON.stringify({ port: this.status?.preferredPort, lan: false }));
    }
  }

  savePort(): void {
    const port = Number(this.draftPort);
    if (!Number.isInteger(port) || port < 1024 || port > 65535) {
      this.error = '请输入 1024–65535 之间的端口';
      return;
    }
    this.run('port', JSON.stringify({ port: port }), '已保存本机端口');
  }

  addProfile(): void {
    if (!this.title.trim() || !this.source.trim()) {
      this.error = '请填写配置名称和内容';
      return;
    }
    if (this.subscription && !this.source.trim().startsWith('https://')) {
      this.error = '订阅地址须使用 HTTPS';
      return;
    }
    this.run('library', JSON.stringify({
      action: 'create', name: this.title.trim(), revision: this.library?.revision,
      yaml: this.subscription ? '' : this.source, url: this.subscription ? this.source.trim() : ''
    }), '已保存新配置，在下方点击「应用」即可切换');
  }

  toggleCapture(): void {
    if (this.status?.capture.mode !== 'off') {
      this.run('capture', JSON.stringify({ capture: { mode: 'off' } as Scope }));
      return;
    }
    try {
      const hosts = domains(this.target);
      this.getUIContext().showAlertDialog({
        title: '开始指定抓包？',
        message: '仅记录流经本机代理的以下目标，请确认已获授权。HTTPS 保持加密。\n\n' + hosts.join('、'),
        primaryButton: { value: '取消', action: () => {} },
        secondaryButton: {
          value: '开始抓包', action: () => {
            this.run('capture', JSON.stringify({ capture: { mode: 'scope', hosts: hosts } as Scope }));
          }
        }
      });
    } catch (e) {
      this.error = (e as Error).message || '请检查抓包范围';
    }
  }

  @Builder
  section(label: string) {
    Text(label).fontSize(17).fontWeight(FontWeight.Bold).fontColor(INK).width('100%')
  }

  @Builder
  hint(value: string) {
    Text(value).fontSize(13).lineHeight(20).fontColor(MUTED).width('100%')
  }

  @Builder
  metric(label: string, field: string) {
    Column({ space: 5 }) {
      Text(label).fontSize(12).fontColor('#BDD5F4')
      Text(field === 'connections' ? (this.dashboard?.connections ?? 0).toString() :
        traffic(field === 'upload' ? this.status?.upload ?? 0 : this.status?.download ?? 0))
        .fontSize(17).fontColor(WHITE).fontWeight(FontWeight.Medium).maxLines(1)
    }.alignItems(HorizontalAlign.Start).layoutWeight(1)
  }

  @Builder
  modeButton(label: string, value: string) {
    Button(label).type(ButtonType.Normal).height(38).borderRadius(12)
      .layoutWeight(1).fontSize(14).fontWeight(FontWeight.Medium)
      .fontColor(this.status?.mode === value ? WHITE : INK)
      .backgroundColor(this.status?.mode === value ? BLUE : BG)
      .onClick(() => this.run('mode', JSON.stringify({ mode: value })))
  }

  @Builder
  overview() {
    Column({ space: 18 }) {
      Row({ space: 7 }) {
        Circle().width(8).height(8).fill(this.status?.port ? '#58E1C4' : '#B8C9DF')
        Text(this.status?.port ? '代理运行中' : '代理已停止').fontSize(14).fontColor(WHITE)
        Blank()
        Text('HTTP  /  SOCKS5').fontSize(12).fontColor('#BCD4F4')
      }.width('100%')
      Text('127.0.0.1:' + (this.status?.port || this.status?.preferredPort))
        .fontSize(28).fontWeight(FontWeight.Bold).fontColor(WHITE).width('100%').copyOption(CopyOptions.LocalDevice)
      Row({ space: 8 }) {
        this.metric('上传 / 秒', 'upload')
        this.metric('下载 / 秒', 'download')
        this.metric('活跃连接', 'connections')
      }.width('100%')
      Button(this.status?.port ? '停止代理' : '启动代理').width('100%').height(46)
        .fontSize(16).fontWeight(FontWeight.Bold).fontColor(this.status?.port ? RED : INK)
        .backgroundColor(this.status?.port ? WHITE : '#7CE9D3')
        .onClick(() => this.toggle())
    }.padding(20).borderRadius(22).width('100%').linearGradient({
      angle: 115, colors: [['#103763', 0], ['#174D88', 1]]
    })

    Column({ space: 12 }) {
      this.section('分流模式')
      Row({ space: 8 }) {
        this.modeButton('规则', 'rule')
        this.modeButton('全局', 'global')
        this.modeButton('直连', 'direct')
      }.width('100%')
      Text((this.dashboard?.profile || '当前配置') + '   ·   ' +
        (this.dashboard?.nodeCount ?? 0) + ' 个节点   ·   ' + (this.dashboard?.ruleCount ?? 0) + ' 条规则').fontSize(13).lineHeight(20).fontColor(MUTED).width('100%')
    }.card()

    Column({ space: 10 }) {
      this.section('本机端口')
      if (!this.status?.port) {
        Row({ space: 10 }) {
          TextInput({ text: this.draftPort }).type(InputType.Number).maxLength(5).layoutWeight(1)
            .height(42).fontColor(INK).backgroundColor(BG).onChange((v) => { this.draftPort = v; })
          Button('保存端口').fontSize(14).height(42).backgroundColor(PALE).fontColor(BLUE)
            .onClick(() => this.savePort())
        }
      }
      this.hint('在测试应用中手动填写上方代理地址。仅监听本机，切到后台后系统可能暂停应用。')
    }.card()

    Column({ space: 12 }) {
      this.section('最近连接')
      if (!this.dashboard?.recent?.length) {
        this.hint('通过代理访问一次测试接口后，可在这里查看命中规则与出口。')
      } else {
        ForEach(this.dashboard?.recent, (item: Connection) => {
          Column({ space: 4 }) {
            Text(item.host || '本地连接').fontSize(15).fontColor(INK).fontWeight(FontWeight.Medium)
            this.hint(item.inbound + ' · ' + (item.rule || '默认') + ' → ' + (item.chain?.join(' → ') || '—'))
          }.width('100%').alignItems(HorizontalAlign.Start)
        })
      }
    }.card()
  }
  @Builder
  profiles() {
    Column({ space: 14 }) {
      Row() {
        Text('配置库').fontSize(18).fontWeight(FontWeight.Bold).fontColor(INK)
        Blank()
        Button(this.editing ? '取消' : '新增配置').fontSize(14).backgroundColor(PALE).fontColor(BLUE)
          .onClick(() => {
            this.editing = !this.editing;
            this.source = '';
            this.title = '';
            this.note = '';
            this.error = '';
          })
      }.width('100%')
      if (this.editing) {
        TextInput({ text: this.title, placeholder: '配置名称' }).maxLength(64)
          .fontColor(INK).backgroundColor(BG).onChange((v) => { this.title = v; })
        Row({ space: 12 }) {
          Text('使用 HTTPS 订阅').fontSize(15).fontColor(INK)
          Blank()
          Toggle({ type: ToggleType.Switch, isOn: this.subscription }).selectedColor(BLUE)
            .onChange((v) => { this.subscription = v; this.source = ''; })
        }.width('100%')
        if (this.subscription) {
          TextInput({ text: this.source, placeholder: 'https://…' }).type(InputType.Password)
            .fontColor(INK).backgroundColor(BG).onChange((v) => { this.source = v; })
          this.hint('仅添加可信订阅，保存时会访问该地址。')
        } else {
          if (!this.source) {
            Button('填入直连示例').fontColor(BLUE).fontSize(14).backgroundColor(PALE)
              .onClick(() => {
                if (!this.title.trim()) this.title = '直连示例';
                this.source = 'mode: rule\nrules:\n  - MATCH,DIRECT\n';
              })
          }
          TextArea({ text: this.source, placeholder: '粘贴 Mihomo YAML 或 JSON' }).height(166)
            .fontSize(14).fontColor(INK).backgroundColor(BG).onChange((v) => { this.source = v; })
        }
        Button('校验并保存').width('100%').backgroundColor(BLUE).onClick(() => this.addProfile())
      } else {
        ForEach(this.library?.entries ?? [], (item: Profile) => {
          Row({ space: 6 }) {
            Column({ space: 4 }) {
              Text(item.name).fontSize(16).fontWeight(FontWeight.Medium).fontColor(INK)
              this.hint(item.subscription ? '订阅配置' : '本地配置')
            }.alignItems(HorizontalAlign.Start).layoutWeight(1)
            if (item.subscription) {
              Button('更新').fontColor(BLUE).fontSize(13).backgroundColor(BG)
                .onClick(() => this.run('library', JSON.stringify({
                  action: 'refresh', id: item.id, revision: this.library?.revision
                }), '订阅已更新'))
            }
            if (item.id === this.library?.active) {
              Text('使用中').fontSize(14).fontWeight(FontWeight.Bold).fontColor('#087966')
            } else {
              Button('应用').fontColor(BLUE).fontSize(14).backgroundColor(PALE)
                .onClick(() => this.run('library', JSON.stringify({
                  action: 'switch', id: item.id, revision: this.library?.revision
                }), '已切换到 ' + item.name))
            }
          }.width('100%')
        })
      }
    }.card()

    Column({ space: 12 }) {
      this.section('策略组')
      this.hint('手动选择出口时，仅影响新建连接。')
      ForEach(Object.keys(this.nodes).filter((name: string) => this.nodes[name].all?.length > 0),
        (name: string) => {
          Row({ space: 6 }) {
            Text(name).layoutWeight(1).fontColor(INK).fontSize(15)
            if (this.nodes[name].type === 'Selector') {
              Select(this.nodes[name].all.map((node: string): SelectOption => {
                const entry: SelectOption = { value: node };
                return entry;
              })).value(this.nodes[name].now).fontColor(BLUE).backgroundColor(PALE)
                .constraintSize({ maxWidth: '60%' })
                .onSelect((index: number) => {
                  this.run('select', JSON.stringify({
                    group: name, name: this.nodes[name].all[index], revision: this.nodes[name].revision
                  }));
                })
            } else {
              Text(this.nodes[name].now).fontColor(MUTED).fontSize(14)
            }
          }.width('100%')
        })
    }.card()
  }

  @Builder
  capture() {
    Column({ space: 12 }) {
      Text(this.status?.capture.mode === 'off' ? '指定抓包' : '正在抓包')
        .fontSize(17).fontWeight(FontWeight.Bold).fontColor(INK).width('100%')
      this.hint('只调试已获授权的 HTTP 流量。HTTPS 保持加密，停止代理会同时关闭抓包。')
      TextInput({ text: this.target, placeholder: '目标域名或 IPv4 地址' })
        .fontColor(INK).backgroundColor(BG).enabled(this.status?.capture.mode === 'off')
        .onChange((v) => { this.target = v; })
      if (this.status?.capture.mode === 'off' && this.dashboard?.recent?.[0]?.host) {
        Button('填入最近目标 · ' + this.dashboard?.recent?.[0]?.host)
          .fontSize(13).backgroundColor(PALE).fontColor(BLUE).constraintSize({ maxWidth: '100%' })
          .onClick(() => { this.target = this.dashboard?.recent?.[0]?.host ?? ''; })
      }
      if (!this.status?.port) {
        this.hint('请先在「概览」启动代理。')
      }
      Button(this.status?.capture.mode === 'off' ? '指定目标并开始' : '停止抓包')
        .enabled(!!this.status?.port).width('100%').height(44)
        .backgroundColor(this.status?.capture.mode === 'off' ? BLUE : RED)
        .onClick(() => this.toggleCapture())
    }.card()
    Column({ space: 12 }) {
      Row() {
        Text('HTTP 会话').fontSize(17).fontWeight(FontWeight.Bold).fontColor(INK)
        Blank()
        if (this.sessions.length) {
          Button('清空').backgroundColor(BG).fontColor(RED).fontSize(13)
            .onClick(() => {
              this.getUIContext().showAlertDialog({
                title: '清空本机记录？', message: '将删除当前会话和连接历史，无法撤销。',
                primaryButton: { value: '取消', action: () => {} },
                secondaryButton: { value: '清空', action: () => { this.run('clear'); } }
              });
            })
        }
      }.width('100%')
      if (this.sessions.length === 0) {
        this.hint('暂无会话。开启指定抓包后，在测试应用中重新发起请求。')
      } else {
        this.hint('最多显示最近 50 条，点击展开地址。')
        ForEach(this.sessions, (s: Session) => {
          Column({ space: 6 }) {
            Row() {
              Text(s.request?.method ?? 'HTTP').fontColor(BLUE).fontSize(14).fontWeight(FontWeight.Bold)
              Blank()
              Text((s.response?.status?.toString() ?? '等待响应') + '   ·   ' + (s.duration ?? 0) + ' ms')
                .fontColor(MUTED).fontSize(14)
            }.width('100%')
            Text(s.request?.url ?? '').fontColor(INK).fontSize(14)
              .width('100%').maxLines(this.selected === s.id ? 20 : 1).textOverflow({ overflow: TextOverflow.Ellipsis })
          }.onClick(() => { this.selected = this.selected === s.id ? '' : s.id; })
          Divider().color('#E4EAF0')
        })
      }
    }.card()
  }

  @Builder
  tab(index: number, label: string) {
    Button(label).backgroundColor(this.page === index ? PALE : WHITE)
      .fontColor(this.page === index ? BLUE : MUTED).fontSize(16).fontWeight(FontWeight.Medium)
      .layoutWeight(1).height(44).enabled(!this.busy && !!this.status)
      .onClick(() => {
        this.page = index;
        this.scroller.scrollEdge(Edge.Top);
        this.run();
      })
  }

  build() {
    Column() {
      Row({ space: 10 }) {
        Image($r('app.media.logo')).height(36).width(36).borderRadius(10)
        Column({ space: 1 }) {
          Text('流镜 FlowLens').fontWeight(FontWeight.Bold).fontSize(20).fontColor(INK)
          Text('HarmonyOS  ·  ' + (this.status?.version ?? '加载中')).fontColor(MUTED).fontSize(12)
        }.alignItems(HorizontalAlign.Start)
        Blank()
        if (this.busy) {
          LoadingProgress().height(24).width(24).color(BLUE)
        } else if (this.status) {
          Button('刷新').fontSize(14).height(36).backgroundColor(WHITE).fontColor(BLUE)
            .onClick(() => this.run())
        }
      }.width('100%').padding({ left: 20, right: 20, top: 16, bottom: 15 })
      if (this.error || this.note || this.status?.warning) {
        Row({ space: 10 }) {
          Text(this.error || this.note || this.status?.warning || '').fontSize(14)
            .fontColor(this.error || !this.note ? RED : '#087966').layoutWeight(1).maxLines(4)
          if (this.error) {
            Button('重试').backgroundColor(WHITE).fontColor(BLUE).fontSize(14)
              .onClick(() => { this.status ? this.run() : this.start(); })
          }
        }.padding({ left: 20, right: 20, bottom: 10 }).width('100%')
      }
      Scroll(this.scroller) {
        Column({ space: 14 }) {
          if (this.status) {
            if (this.page === 0) {
              this.overview()
            } else if (this.page === 1) {
              this.profiles()
            } else {
              this.capture()
            }
          } else {
            Text(this.busy ? '正在加载本机内核…' : '内核未就绪').fontSize(13).fontColor(MUTED)
          }
        }.width('100%').constraintSize({ maxWidth: 720 }).padding({ left: 16, right: 16, bottom: 24 })
          .enabled(!this.busy)
      }.width('100%').layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Off)
      Row({ space: 8 }) {
        this.tab(0, '概览')
        this.tab(1, '配置')
        this.tab(2, '抓包')
      }.width('100%').padding(12).backgroundColor(WHITE)
    }.width('100%').height('100%').backgroundColor(BG)
  }
}

@Extend(Column)
function card() {
  .padding(16).borderRadius(19).width('100%').backgroundColor(WHITE).alignItems(HorizontalAlign.Start)
}
