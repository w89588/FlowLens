import nativeCore from 'libflowlens.so';

interface Reply<T> {
  success?: boolean
  message?: string
  data: T
}

export interface Status {
  version: string
  port: number
  preferredPort: number
  upload: number
  download: number
  mode: string
  warning: string
  capture: Scope
}

export interface Scope {
  mode: string
  hosts?: string[]
}

export interface Connection {
  host: string
  inbound: string
  network: string
  rule: string
  chain: string[]
  time: number
}

export interface Dashboard {
  connections: number
  profile: string
  nodeCount: number
  ruleCount: number
  uploadTotal: number
  downloadTotal: number
  recent: Connection[]
}

export interface Profile {
  name: string
  id: string
  subscription: boolean
}

export interface Library {
  active: string
  revision: string
  entries: Profile[]
}

export interface Group {
  type: string
  now: string
  all: string[]
  revision: string
}

interface RequestInfo {
  method: string
  url: string
}

interface ResponseInfo {
  status: number
}

export interface Session {
  id: string
  request?: RequestInfo
  response?: ResponseInfo
  duration?: number
}

export async function call<T>(action: string, payload: string = '{}'): Promise<T> {
  const response: Reply<T> = JSON.parse(await nativeCore.invoke(action, payload)) as Reply<T>;
  if (response.success === false) {
    throw new Error(response.message || '操作失败，请重试');
  }
  return response.data;
}

export function traffic(value: number): string {
  if (value >= 1048576) return (value / 1048576).toFixed(1) + ' MiB';
  if (value >= 1024) return (value / 1024).toFixed(1) + ' KiB';
  return Math.max(0, value).toFixed(0) + ' B';
}

export function domains(text: string): string[] {
  const entries: string[] = text.trim().toLowerCase().split(/[\s,，]+/);
  if (entries.length > 64 || entries.some((s: string) => s.length > 253 ||
    !/^(\*\.)?[a-z0-9]([a-z0-9.-]*[a-z0-9])?$/.test(s) || s.includes('..'))) {
    throw new Error('请输入域名或 IPv4 地址，多个目标用空格分隔，最多 64 个');
  }
  return entries;
}
