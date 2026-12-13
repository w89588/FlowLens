import { connection } from '@kit.NetworkKit'
import { call } from '../pages/Core'

export class NetworkMonitor {
  private observer?: connection.NetConnection
  private revision: number = 0

  start(): void {
    if (!this.observer) {
      const observer = connection.createNetConnection()
      this.observer = observer
      observer.on('netAvailable', () => this.refresh())
      observer.on('netLost', () => this.refresh())
      observer.on('netConnectionPropertiesChange', () => this.refresh())
      observer.on('netCapabilitiesChange', () => this.refresh())
      observer.register(() => this.refresh())
    }
    this.refresh()
  }

  stop(): void {
    this.revision++
    this.observer?.unregister(() => {})
    this.observer = undefined
  }

  private refresh(): void {
    this.read(++this.revision).catch(() => {})
  }

  private async read(version: number): Promise<void> {
    const net = await connection.getDefaultNet()
    const online = net.netId > 0
    let kind = ''
    let dns = ''
    let lan = ''
    let all = ''
    let gateway = ''
    if (online) {
      const bearers = (await connection.getNetCapabilities(net)).bearerTypes
      if (bearers.includes(connection.NetBearType.BEARER_VPN)) {
        if (await call('state') === 'active') {
          return
        }
        kind = 'vpn'
      } else if (bearers.includes(connection.NetBearType.BEARER_WIFI)) {
        kind = 'wifi'
      } else if (bearers.includes(connection.NetBearType.BEARER_ETHERNET)) {
        kind = 'ethernet'
      } else {
        kind = bearers.includes(connection.NetBearType.BEARER_CELLULAR) ? 'cellular' : 'other'
      }
      const props = await connection.getConnectionProperties(net)
      all = props.linkAddresses.map((item: connection.LinkAddress) => item.address.address)
        .filter((ip: string) => !ip.includes('%')).join(' ')
      dns = props.dnses.map((item: connection.NetAddress) => item.address).join(' ')
      if (kind === 'wifi' || kind === 'ethernet') {
        lan = all
        gateway = props.routes.filter((r: connection.RouteInfo) => r.isDefaultRoute && r.hasGateway)
          .map((r: connection.RouteInfo) => r.gateway.address).sort().join(',')
      }
    }
    if (version === this.revision) {
      await call('network', JSON.stringify({ Kind: kind, Gateway: gateway, Online: online,
        Revision: Math.max(0, net.netId), DNS: dns, Lan: lan, All: all }))
    }
  }
}
