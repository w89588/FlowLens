import { FlutterAbility, FlutterEngine, MethodCall, MethodCallHandler, MethodChannel, MethodResult } from '@ohos/flutter_ohos'
import { Want } from '@kit.AbilityKit'
import { vpnExtension } from '@kit.NetworkKit'
import { scanBarcode, scanCore } from '@kit.ScanKit'
import { call } from '../pages/Core'
import { openDocument, saveDocument, exportUpdate, certificateStatus, installCertificate } from './Documents'
import { NetworkMonitor } from './Network'
import { settingsMaterial } from './Vault'

export default class EntryAbility extends FlutterAbility implements MethodCallHandler {
  private channel?: MethodChannel
  private monitor: NetworkMonitor = new NetworkMonitor()
  private starting: boolean = false

  configureFlutterEngine(engine: FlutterEngine): void {
    super.configureFlutterEngine(engine)
    this.channel = new MethodChannel(engine.getDartExecutor(), 'dev.flowlens/core')
    this.channel.setMethodCallHandler(this)
  }

  onDestroy(): void {
    this.monitor.stop()
    this.channel?.setMethodCallHandler(null)
    super.onDestroy()
  }

  onMethodCall(method: MethodCall, result: MethodResult): void {
    this.dispatch(method, result).catch((e: Error) => {
      result.error('native', e?.message || '系统操作未完成', null)
    })
  }

  private async dispatch(method: MethodCall, result: MethodResult): Promise<void> {
    switch (method.method) {
      case 'start':
        const material = await settingsMaterial()
        try {
          const endpoint = await call('start', JSON.stringify({ Dir: this.context.filesDir, Material: Array.from(material) }))
          this.monitor.start()
          result.success(endpoint)
        } finally {
          material.fill(0)
        }
        return
      case 'vpn':
        result.success(await this.vpn(method.args as boolean))
        return
      case 'lan':
        result.success(true)
        return
      case 'openPem':
      case 'openProfile':
      case 'openArchive':
      case 'openBackup':
        result.success(await openDocument(this.context, method.method))
        return
      case 'saveUpdate':
        result.success(await exportUpdate(this.context, method.argument('hapName') as string))
        return
      case 'save':
        result.success(await saveDocument(this.context, method.argument('name') as string,
          method.argument('data') as Uint8Array))
        return
      case 'caStatus':
        result.success(await certificateStatus(method.argument('sha256') as string))
        return
      case 'installCA':
        result.success(await installCertificate(this.context, method.argument('der') as Uint8Array))
        return
      case 'scanQr':
        const scan = await scanBarcode.startScanForResult(this.context,
          { scanTypes: [scanCore.ScanType.QR_CODE], enableAlbum: true })
        result.success(scan.originalValue || null)
        return
      case 'openReleasePage':
        await this.context.startAbility({ action: 'ohos.want.action.viewData', entities: ['entity.system.browsable'],
          uri: 'https://github.com/w89588/FlowLens/releases/latest' })
        result.success(null)
        return
      default:
        result.notImplemented()
    }
  }

  // Some system images never settle the startup promise if their
  // authorization component is missing. Always give control back to Flutter.
  private async bounded(request: Promise<void>, ms: number): Promise<void> {
    let timer = -1
    const timeout = new Promise<void>((resolve, reject) => {
      timer = setTimeout(() => reject(new Error('未收到系统 VPN 授权结果，请检查设备是否支持 VPN 授权。')), ms)
    })
    try {
      await Promise.race([request, timeout])
    } finally {
      clearTimeout(timer)
    }
  }

  private async vpn(on: boolean): Promise<boolean> {
    const want: Want = { bundleName: this.context.abilityInfo.bundleName, abilityName: 'FlowLensVpn' }
    if (!on) {
      await call('stopVpn')
      await this.bounded(vpnExtension.stopVpnExtensionAbility(want), 2000).catch(() => {})
      return false
    }
    if (this.starting) {
      throw new Error('正在等待 VPN 授权')
    }
    this.starting = true
    try {
      if (await call('state') === 'active') {
        return true
      }
      await call('prepare')
      await this.bounded(vpnExtension.startVpnExtensionAbility(want), 45000)
      for (let i = 0; i < 330; i++) {
        const state = await call('state')
        if (state === 'active') {
          return true
        }
        if (state !== 'pending') {
          throw new Error(state === 'off' ? 'VPN 已关闭' : state)
        }
        await new Promise<void>((resolve) => setTimeout(resolve, 200))
      }
      throw new Error('等待系统 VPN 授权超时')
    } catch (e) {
      await call('stopVpn')
      await this.bounded(vpnExtension.stopVpnExtensionAbility(want), 2000).catch(() => {})
      throw e as Error
    } finally {
      this.starting = false
    }
  }
}
