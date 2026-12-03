const $ = id => document.getElementById(id);
const uuid = () => crypto.randomUUID().toUpperCase();

export function installMontagePanel({ state, selected, request }) {
  const dialog = $('montage-panel'), choices = $('montage-item'), clips = $('montage-clip'), source = $('montage-asset');
  let draft, pending = false;
  const assets = () => state().sources.filter(asset => ['image', 'video', 'audio'].includes(asset.kind));
  const activeAsset = () => assets().find(asset => asset.id === source.value);

  function error(message = '') {
    $('montage-error').textContent = message;
    $('montage-error').hidden = !message;
  }

  function showAssetFields() {
    const asset = activeAsset();
    $('clip-trim').hidden = asset?.kind === 'image';
    $('clip-sound-label').hidden = asset?.kind !== 'video';
  }

  function refreshAssets(assetID) {
    const available = assets();
    source.replaceChildren(...available.map(asset => new Option(`${asset.name} · ${asset.kind}`, asset.id)));
    if (available.some(asset => asset.id === assetID)) source.value = assetID;
    $('montage-clip-fields').disabled = !available.length;
    showAssetFields();
  }

  function fillClip() {
    const clip = draft.clips.find(item => item.id === clips.value);
    refreshAssets(clip?.assetID);
    $('clip-start').value = clip?.start ?? 0;
    $('clip-duration').value = clip?.duration ?? 1;
    $('clip-fade').value = clip?.crossfadeIn ?? 0;
    $('clip-in').value = clip?.sourceIn ?? 0;
    $('clip-out').value = clip?.sourceOut ?? 1;
    $('clip-rate').value = clip?.rate ?? 1;
    $('clip-loop').checked = clip?.loop ?? false;
    $('clip-sound').checked = clip?.audioEnabled ?? false;
    $('clip-remove').disabled = !clip;
  }

  function refreshClips(id = '') {
    const list = [...draft.clips].sort((a, b) => a.start - b.start);
    clips.replaceChildren(new Option('New clip', ''), ...list.map(clip => {
      const asset = assets().find(item => item.id === clip.assetID);
      return new Option(`${clip.start} s · ${asset?.name ?? 'Media'}`, clip.id);
    }));
    clips.value = id;
    fillClip();
  }

  function fillMontage() {
    const existing = state().montages.find(item => item.id === choices.value);
    draft = existing ? structuredClone(existing) : { id: uuid(), name: 'Montage', duration: 10, loop: false, gapMode: 'black', clips: [] };
    $('montage-name').value = draft.name;
    $('montage-duration').value = draft.duration;
    $('montage-gap').value = draft.gapMode;
    $('montage-loop').checked = draft.loop;
    $('montage-remove').disabled = !existing;
    refreshClips();
    error();
  }

  function refreshMontages(id = '') {
    const list = state().montages;
    choices.replaceChildren(new Option('New montage', ''), ...list.map(item => new Option(item.name, item.id)));
    choices.value = list.some(item => item.id === id) ? id : '';
    fillMontage();
  }

  async function change(action, data, done) {
    if (pending) return;
    pending = true;
    try {
      if (await request(action, data)) { error(); done(); }
      else error($('status').textContent);
    } finally { pending = false; }
  }

  $('open-montage').addEventListener('click', () => {
    const layer = state().layers.find(item => item.id === selected());
    refreshMontages(layer?.assetID);
    dialog.showModal();
  });
  $('montage-close').addEventListener('click', () => dialog.close());
  $('montage-import').addEventListener('click', () => change('importMontageAsset', {}, () => refreshAssets(assets().at(-1)?.id)));
  $('montage-remove').addEventListener('click', () => change('removeMontage', { montageID: draft.id }, refreshMontages));
  choices.addEventListener('change', fillMontage);
  clips.addEventListener('change', fillClip);
  source.addEventListener('change', showAssetFields);

  $('clip-save').addEventListener('click', () => {
    const asset = activeAsset();
    if (!asset) return;
    const image = asset.kind === 'image';
    const start = $('clip-start').valueAsNumber, duration = $('clip-duration').valueAsNumber, fade = $('clip-fade').valueAsNumber;
    const sourceIn = image ? 0 : $('clip-in').valueAsNumber, sourceOut = image ? 1 : $('clip-out').valueAsNumber;
    const rate = image ? 1 : $('clip-rate').valueAsNumber;
    if (![start, duration, fade, sourceIn, sourceOut, rate].every(Number.isFinite)) { error('Enter a finite value in each clip timing field.'); return; }
    const id = clips.value || uuid();
    const clip = { id, assetID: asset.id, start, duration, sourceIn, sourceOut, rate, loop: !image && $('clip-loop').checked };
    if (fade > 0) clip.crossfadeIn = fade;
    if (asset.kind === 'video' && $('clip-sound').checked) clip.audioEnabled = true;
    const index = draft.clips.findIndex(item => item.id === id);
    if (index < 0) draft.clips.push(clip);
    else draft.clips[index] = clip;
    refreshClips(id);
    error();
  });
  $('clip-remove').addEventListener('click', () => { draft.clips = draft.clips.filter(item => item.id !== clips.value); refreshClips(); });
  $('montage-form').addEventListener('submit', event => {
    event.preventDefault();
    const updated = { ...draft, name: $('montage-name').value.trim(), duration: $('montage-duration').valueAsNumber,
      loop: $('montage-loop').checked, gapMode: $('montage-gap').value };
    change('saveMontage', { montage: updated }, () => refreshMontages(updated.id));
  });
}
