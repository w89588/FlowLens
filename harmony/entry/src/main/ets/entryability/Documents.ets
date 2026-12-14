import { common } from '@kit.AbilityKit'
import { fileIo as fs, fileUri, picker } from '@kit.CoreFileKit'
import { certificateManager as certManager, certificateManagerDialog as certManagerDialog } from '@kit.DeviceCertificateKit'
import { deviceInfo, BusinessError } from '@kit.BasicServicesKit'

export async function openDocument(context: common.UIAbilityContext, method: string):
  Promise<Uint8Array | Map<string, Object> | null> {
  const files = await new picker.DocumentViewPicker(context).select({ maxSelectNumber: 1 })
  if (!files.length) {
    return null
  }
  const limit = (method === 'openBackup' ? 64 : method === 'openArchive' ? 20 :
    method === 'openProfile' ? 8 : 2) * 1024 * 1024
  const file = await fs.open(files[0], fs.OpenMode.READ_ONLY)
  try {
    const size = (await fs.stat(file.fd)).size
    if (size <= 0 || size > limit) {
      throw new Error('文件为空或超过大小限制 ' + (limit / 1048576).toString() + ' MiB')
    }
    const bytes = new Uint8Array(size)
    let done = 0
    while (done < size) {
      const chunk = new ArrayBuffer(Math.min(size - done, 1024 * 1024))
      const n = await fs.read(file.fd, chunk)
      if (n <= 0) {
        throw new Error('读取时文件发生变化，请重新选择')
      }
      bytes.set(new Uint8Array(chunk, 0, n), done)
      done += n
    }
    if ((await fs.stat(file.fd)).size !== size) {
      throw new Error('读取时文件发生变化，请重新选择')
    }
    if (method !== 'openProfile') {
      return bytes
    }
    const result = new Map<string, Object>()
    result.set('name', new fileUri.FileUri(files[0]).name)
    result.set('bytes', bytes)
    return result
  } finally {
    await fs.close(file)
  }
}

export async function saveDocument(context: common.UIAbilityContext, name: string, data: Uint8Array): Promise<string> {
  if (!name || name.includes('/') || name.includes('\\') || name === '.' || name === '..') {
    throw new Error('文件名无效')
  }
  const files = await new picker.DocumentViewPicker(context).save({ newFileNames: [name] })
  if (!files.length) {
    throw new Error('已取消保存')
  }
  const file = await fs.open(files[0], fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC)
  try {
    let done = 0
    while (done < data.byteLength) {
      const start = data.byteOffset + done
      const n = await fs.write(file.fd, data.buffer.slice(start, start + Math.min(1048576, data.byteLength - done)))
      if (n <= 0) {
        throw new Error('写入文件失败')
      }
      done += n
    }
    await fs.fsync(file.fd)
    return new fileUri.FileUri(files[0]).name
  } finally {
    await fs.close(file)
  }
}

// The engine rechecks the release digest before returning the basename.
export async function exportUpdate(context: common.UIAbilityContext, name: string): Promise<string> {
  if (!/^FlowLens-[0-9]+\.[0-9]+\.[0-9]+-harmonyos-(arm64-unsigned|x64-emulator)\.hap$/.test(name)) {
    throw new Error('无效的 HAP 文件名')
  }
  const source = await fs.open(context.filesDir + '/FlowLens/updates/' + name, fs.OpenMode.READ_ONLY)
  try {
    const files = await new picker.DocumentViewPicker(context).save({ newFileNames: [name] })
    if (files.length === 0) {
      return '已取消导出'
    }
    const target = await fs.open(files[0], fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC)
    try {
      await fs.copyFile(source.fd, target.fd)
      await fs.fsync(target.fd)
    } finally {
      await fs.close(target)
    }
    return '已保存 ' + new fileUri.FileUri(files[0]).name
  } finally {
    await fs.close(source)
  }
}

export async function certificateStatus(sha256: string): Promise<Map<string, Object>> {
  const status = new Map<string, Object>()
  status.set('manual', deviceInfo.sdkApiVersion < 14)
  try {
    const list = (await certManager.getAllUserTrustedCertificates()).certList
    if (list === undefined || !/^[A-Fa-f0-9]{64}$/.test(sha256)) {
      throw new Error('无法核对证书')
    }
    let enabled = false
    for (const cert of list) {
      const info = (await certManager.getUserTrustedCertificate(cert.uri)).certInfo
      if (info && info.fingerprintSha256.replace(/[:\s]/g, '').toUpperCase() === sha256.toUpperCase() && info.state) {
        enabled = true
        break
      }
    }
    status.set('trusted', enabled)
    status.set('detail', enabled ? '已核对当前用户 CA 指纹，应用仍可能单独限制信任。' :
      '未检测到已启用的同指纹 CA。仅在授权测试设备上安装。')
  } catch {
    status.set('detail', '无法读取系统用户 CA 列表，请在系统设置中核对 SHA-256 指纹。')
  }
  return status
}

export async function installCertificate(context: common.UIAbilityContext, der: Uint8Array): Promise<string> {
  if (deviceInfo.sdkApiVersion < 14) {
    throw new Error('请导出证书并在系统设置中手动安装')
  }
  try {
    await certManagerDialog.openInstallCertificateDialog(context, certManagerDialog.CertificateType.CA_CERT,
      certManagerDialog.CertificateScope.CURRENT_USER, der)
    return '系统已返回安装结果，请重新检测证书指纹。'
  } catch (e) {
    if ((e as BusinessError).code === 29700002) {
      return '已取消安装'
    }
    return '系统未完成安装。请导出公开证书，在测试设备的安全设置中安装并核对指纹。'
  }
}
