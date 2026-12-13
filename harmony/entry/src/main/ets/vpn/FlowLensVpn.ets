import { VpnExtensionAbility, vpnExtension, connection } from '@kit.NetworkKit'
import { bundleManager } from '@kit.AbilityKit'
import { deviceInfo } from '@kit.BasicServicesKit'
import { call } from '../pages/Core'

interface Settings {
  mtu: number
  dnsHijack: boolean
  routes: string[]
}

interface Session {
  Nonce: string
  Settings: Settings
}

interface Query {
  ID: number
  Src: string
  Dst: string
  Sport: number
  Dport: number
  Proto: number
}

function route(cidr: string): connection.RouteInfo {
  const parts = cidr.split('/')
  const v6 = parts[0].includes(':')
  const family = v6 ? 2 : 1
  const prefix = Number(parts[1])
  return {
    interface: 'tun0',
    destination: { address: { address: parts[0], family: family }, prefixLength: prefix },
    gateway: { address: v6 ? '::' : '0.0.0.0', family: family },
    hasGateway: false,
    isDefaultRoute: prefix === 0
  }
}

function canReadBundles(): boolean {
  try {
    const info = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_REQUESTED_PERMISSION)
    for (let i = 0; i < info.reqPermissionDetails.length; i++) {
      if (info.reqPermissionDetails[i].name === 'ohos.permission.GET_BUNDLE_INFO_PRIVILEGED') {
        return info.permissionGrantStates[i] === bundleManager.PermissionGrantState.PERMISSION_GRANTED
      }
    }
    return false
  } catch {
    return false
  }
}

async function owner(q: Query, resolveBundle: boolean): Promise<string> {
  if (deviceInfo.sdkApiVersion < 23) {
    return ''
  }
  let uid = -1
  try {
    const proto = q.Proto === 6 ? connection.ProtocolType.PROTO_TYPE_TCP : connection.ProtocolType.PROTO_TYPE_UDP
    uid = await connection.getConnectOwnerUid(proto,
      { address: q.Src, port: q.Sport, family: q.Src.includes(':') ? 2 : 1 },
      { address: q.Dst, port: q.Dport, family: q.Dst.includes(':') ? 2 : 1 })
    if (uid > 0) {
      return resolveBundle ? await bundleManager.getBundleNameByUid(uid) : 'UID ' + uid.toString()
    }
  } catch {
    // A numeric UID is useful for diagnosis but never a verified TLS package.
    if (uid > 0) {
      return 'UID ' + uid.toString()
    }
  }
  return ''
}

export default class FlowLensVpn extends VpnExtensionAbility {
  private tunnel?: vpnExtension.VpnConnection
  private closed: boolean = false

  onCreate(): void {
    this.run().catch(() => this.close())
  }

  private async run(): Promise<void> {
    const session = JSON.parse(await call('open', this.context.filesDir)) as Session
    if (this.closed) {
      await call('leave')
      return
    }
    try {
      const settings = session.Settings
      const config: vpnExtension.VpnConfig = {
        addresses: [
          { address: { address: '172.22.44.1', family: 1 }, prefixLength: 30 },
          { address: { address: 'fd42:7072::1', family: 2 }, prefixLength: 126 }
        ],
        mtu: settings.mtu,
        routes: settings.routes.map((cidr: string) => route(cidr)),
        isIPv4Accepted: true,
        isIPv6Accepted: true,
        isBlocking: false,
        blockedApplications: ['dev.procs.flowlens']
      }
      if (settings.dnsHijack) {
        config.dnsAddresses = ['172.22.44.2']
      }
      this.tunnel = vpnExtension.createVpnConnection(this.context)
      const fd = await this.tunnel.create(config)
      await call('join', JSON.stringify({ Nonce: session.Nonce, FD: fd }))
      const resolveBundle = canReadBundles()
      let reply = ''
      while (!this.closed) {
        const message = await call('next', reply)
        if (!message) {
          break
        }
        const q = JSON.parse(message) as Query
        reply = JSON.stringify({ ID: q.ID, Name: await owner(q, resolveBundle) })
      }
    } catch (e) {
      await call('fail', JSON.stringify({ Nonce: session.Nonce,
        Code: ((e as Error)?.message || '系统未创建 VPN').slice(0, 100) })).catch(() => {})
    } finally {
      this.close()
    }
  }

  private close(): void {
    if (!this.closed) {
      this.closed = true
      call('leave').catch(() => {})
      this.tunnel?.destroy().catch(() => {})
    }
  }

  onDestroy(): void {
    this.close()
  }
}
