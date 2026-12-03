export const spoutHeaderSize = 40;

export function parseSpoutFrame(bytes) {
  if (bytes.byteLength < spoutHeaderSize) return null;
  const data = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  if (data.getBigUint64(0) !== 0x41434652414d4531n || data.getBigUint64(24) === 0n) return null;
  const width = data.getUint32(32), height = data.getUint32(36);
  if (width < 1 || height < 1 || width > 1280 || height > 720 || bytes.byteLength !== spoutHeaderSize + width * height * 4) return null;
  return { width, height, pixels: bytes.subarray(spoutHeaderSize),
    key: `${data.getBigUint64(8)}-${data.getBigUint64(16)}-${data.getBigUint64(24)}` };
}
