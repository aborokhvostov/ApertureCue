export function readDMX(buffer) {
  const data = new DataView(buffer);
  if (data.byteLength < 24 || new TextDecoder().decode(new Uint8Array(buffer, 0, 8)) !== 'ACDMXSEQ' || data.getUint16(8) !== 1) {
    throw new Error('Invalid ACDMX sequence.');
  }
  const count = data.getUint32(12), duration = Number(data.getBigUint64(16));
  if (count > 216000 || !Number.isSafeInteger(duration)) throw new Error('ACDMX budget exceeded.');
  const frames = [], universes = new Set();
  let offset = 24;
  for (let index = 0; index < count; index++) {
    const time = Number(data.getBigUint64(offset));
    const tracks = data.getUint16(offset + 8);
    if (!Number.isSafeInteger(time) || time > duration || time <= (frames.at(-1)?.time ?? -1) || tracks > 64) throw new Error('Invalid ACDMX timing.');
    offset += 10;
    const slots = new Map();
    for (let track = 0; track < tracks; track++) {
      const id = data.getUint16(offset), length = data.getUint16(offset + 2);
      offset += 4;
      if (length < 1 || length > 512 || offset + length > data.byteLength || slots.has(id)) throw new Error('Invalid ACDMX slots.');
      universes.add(id);
      slots.set(id, new Uint8Array(buffer, offset, length));
      offset += length;
    }
    frames.push({ time, slots });
  }
  if (offset !== data.byteLength || universes.size > 64) throw new Error('Invalid ACDMX extent.');
  return { duration, universes: [...universes].sort((a, b) => a - b), frames };
}

export function dmxAt(sequence, microseconds, universe) {
  let lo = 0, hi = sequence.frames.length;
  while (lo < hi) {
    const mid = (lo + hi) >>> 1;
    if (sequence.frames[mid].time <= microseconds) lo = mid + 1;
    else hi = mid;
  }
  return lo ? sequence.frames[lo - 1].slots.get(universe) : undefined;
}

export function readVectors(buffer, count) {
  const data = new DataView(buffer), frames = [];
  let offset = 0;
  function header() { return offset + 32 <= data.byteLength && data.getUint32(offset) === 0x494c4441 && data.getUint8(offset + 7) === 5; }
  for (let frame = 0; frame < count; frame++) {
    if (!header() || data.getUint16(offset + 26) !== frame || data.getUint16(offset + 28) !== count) throw new Error('Invalid portable vector frame.');
    const points = data.getUint16(offset + 24);
    offset += 32;
    if (!points || offset + points * 8 > data.byteLength) throw new Error('Invalid portable vector points.');
    frames.push({ offset, points });
    offset += points * 8;
  }
  if (!header() || data.getUint16(offset + 24) !== 0 || data.byteLength !== offset + 32) throw new Error('Invalid portable vector end.');
  return { frames, data };
}

export function drawTracks(canvas, levels, vectors, frame, showLights) {
  const cx = canvas.getContext('2d'), { width, height } = canvas;
  cx.fillStyle = '#08090a';
  cx.fillRect(0, 0, width, height);
  const split = showLights && !!vectors;
  const offset = split ? Math.floor(width * 0.6) : 0;
  if (showLights) {
    const pitch = (split ? offset : width) / 32, row = height / 16;
    for (let index = 0; index < 512; index++) {
      const gain = 21 + (levels?.[index] ?? 0) * 234 / 255;
      cx.fillStyle = `rgb(${gain} ${gain} ${gain})`;
      cx.fillRect(index % 32 * pitch, Math.floor(index / 32) * row, pitch - 1, row - 1);
    }
  }
  if (!vectors?.frames[frame]) return;
  const { offset: start, points } = vectors.frames[frame], data = vectors.data;
  const w = Math.min(width - offset - 12, (height - 12) * 16 / 9), h = w * 9 / 16;
  const x0 = offset + (width - offset - w) / 2, y0 = (height - h) / 2;
  const coordinate = pointer => [x0 + (data.getInt16(pointer) + 32768) * w / 65535,
    y0 + (32767 - data.getInt16(pointer + 2)) * h / 65535];
  for (let index = 1; index < points; index++) {
    const pointer = start + index * 8;
    if (data.getUint8(pointer + 4) & 0x40) continue;
    cx.strokeStyle = `rgb(${data.getUint8(pointer + 7)} ${data.getUint8(pointer + 6)} ${data.getUint8(pointer + 5)})`;
    cx.beginPath();
    cx.moveTo(...coordinate(pointer - 8));
    cx.lineTo(...coordinate(pointer));
    cx.stroke();
  }
}
