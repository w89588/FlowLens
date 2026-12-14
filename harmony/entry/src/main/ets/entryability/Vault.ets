import { huks } from '@kit.UniversalKeystoreKit'
import { util } from '@kit.ArkTS'

const oldAlias = 'dev.procs.flowlens.settings.v1'

// Keep the HMAC key in HUKS. Only the domain-separated wrapping material
// crosses the private in-process NAPI bridge. Never send it to Flutter.
export async function settingsMaterial(): Promise<Uint8Array> {
  const params: huks.HuksParam[] = [
    { tag: huks.HuksTag.HUKS_TAG_ALGORITHM, value: huks.HuksKeyAlg.HUKS_ALG_HMAC },
    { tag: huks.HuksTag.HUKS_TAG_KEY_SIZE, value: 256 },
    { tag: huks.HuksTag.HUKS_TAG_PURPOSE, value: huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_MAC },
    { tag: huks.HuksTag.HUKS_TAG_DIGEST, value: huks.HuksKeyDigest.HUKS_DIGEST_SHA256 }
  ]
  const options: huks.HuksOptions = { properties: params }
  const alias = await huks.hasKeyItem(oldAlias, { properties: [] }) ? oldAlias : 'dev.flowlens.settings.v1'
  if (!await huks.hasKeyItem(alias, { properties: [] })) {
    await huks.generateKeyItem(alias, options)
  }
  const session = await huks.initSession(alias, options)
  try {
    const input = new util.TextEncoder().encodeInto('FlowLens/HarmonyOS/settings-key/v1')
    const response = await huks.finishSession(session.handle, { properties: params, inData: input })
    if (response.outData?.length !== 32) {
      throw new Error('系统密钥服务未返回有效结果')
    }
    return response.outData
  } catch (e) {
    await huks.abortSession(session.handle, { properties: [] }).catch(() => {})
    throw e as Error
  }
}
