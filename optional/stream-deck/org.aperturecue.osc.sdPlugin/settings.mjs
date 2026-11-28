export const action = 'org.aperturecue.osc.send'

export function readSettings(settings) {
  if (!settings || typeof settings.address !== 'string') return null
  const address = settings.address
  if (address.length < 2 || address.length > 256 || !address.startsWith('/') ||
      address.endsWith('/') || address.includes('//') || /[^!-~]|[#*,?\[\]{}]/.test(address)) return null
  const rawPort = String(settings.port ?? '9000')
  if (!/^\d{1,5}$/.test(rawPort)) return null
  const port = Number(rawPort)
  if (port < 1 || port > 65535) return null
  const rawArgument = String(settings.argument ?? '')
  if (rawArgument !== '' && !/^-?\d{1,10}$/.test(rawArgument)) return null
  const argument = rawArgument === '' ? null : Number(rawArgument)
  if (argument !== null && (argument < -2147483648 || argument > 2147483647)) return null
  return {address, port, argument}
}
