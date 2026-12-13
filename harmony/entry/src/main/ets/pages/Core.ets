import nativeCore from 'libflowlens.so'

interface Reply {
  Value: string
  Error: string
}

export async function call(action: string, payload: string = ''): Promise<string> {
  const reply = JSON.parse(await nativeCore.invoke(action, payload)) as Reply
  if (reply.Error.length > 0) {
    throw new Error(reply.Error)
  }
  return reply.Value
}
