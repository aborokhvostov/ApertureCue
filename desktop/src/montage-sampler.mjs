export function prepareMontages(montages, assets) {
  const byID = new Map(assets.map(asset => [asset.id, asset]));
  return new Map(montages.map(montage => {
    const visual = [], audio = [];
    for (const clip of [...montage.clips].sort((a, b) => a.start - b.start)) {
      const asset = byID.get(clip.assetID);
      (asset.kind === 'audio' ? audio : visual).push({ ...clip, asset, end: clip.start + clip.duration });
    }
    return [montage.id, { ...montage, visual, audio }];
  }));
}

function advance(clips, position) {
  let lower = 0, upper = clips.length;
  while (lower < upper) {
    const middle = (lower + upper) >>> 1;
    if (clips[middle].start <= position) lower = middle + 1;
    else upper = middle;
  }
  return lower;
}

function leg(clip, position, weight) {
  if (clip.asset.kind === 'image') return { clip, weight, at: 0, cycle: 0, audioEnd: 0 };
  const span = clip.sourceOut - clip.sourceIn;
  const distance = Math.max(0, position - clip.start) * Math.abs(clip.rate);
  const cycle = clip.loop ? Math.floor(distance / span) : 0;
  const offset = clip.loop ? distance % span : Math.min(distance, span);
  const source = clip.rate < 0 ? clip.sourceOut - offset : clip.sourceIn + offset;
  const upper = clip.sourceOut - Number.EPSILON * Math.abs(clip.sourceOut) / 2;
  const at = Math.min(Math.max(clip.sourceIn, upper), Math.max(clip.sourceIn, source));
  const audioEnd = Math.min(clip.sourceOut, clip.sourceIn + Math.max(0, clip.duration * Math.abs(clip.rate) - cycle * span));
  return { clip, weight, at, cycle, audioEnd };
}

function legs(clips, position, last) {
  const clip = clips[last - 1];
  if (!clip || position >= clip.end) return [];
  const earlier = clips[last - 2];
  if (earlier && clip.crossfadeIn != null && position < earlier.end) {
    const weight = (position - clip.start) / (earlier.end - clip.start);
    return [leg(earlier, position, 1 - weight), leg(clip, position, weight)];
  }
  return [leg(clip, position, 1)];
}

export function sampleMontage(montage, time) {
  const local = montage.loop ? time % montage.duration : Math.min(time, montage.duration);
  const next = advance(montage.visual, local);
  const visual = legs(montage.visual, local, next);
  const audio = [...visual.filter(item => item.clip.audioEnabled === true), ...legs(montage.audio, local, advance(montage.audio, local))];
  const upcoming = montage.visual[next];
  return { visual, audio, preload: upcoming?.start - local < 0.3 ? leg(upcoming, upcoming.start, 0) : null };
}
