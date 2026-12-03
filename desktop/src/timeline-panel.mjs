const $ = id => document.getElementById(id);

export function installTimelinePanel({ state, time, request }) {
  const dialog = $('timeline-panel'), marker = $('scene-marker'), scene = $('scene-choice');
  let pending = false;
  const markers = () => state().timeline.markers.filter(item => item.action === 'cue').sort((a, b) => a.time - b.time);
  function syncMarker() {
    const existing = markers().find(item => item.id === marker.value);
    $('scene-time').value = existing?.time ?? Math.max(0.001, Number(time().toFixed(3)));
    if (existing) scene.value = existing.cueID;
    $('remove-marker').disabled = !existing;
  }
  function refresh() {
    const prior = marker.value;
    const project = state();
    $('timeline-duration').value = project.timeline.duration;
    scene.replaceChildren(...project.scenes.map(item => new Option(item.name, item.id)));
    marker.replaceChildren(new Option('New marker', ''), ...markers().map(item => new Option(`${item.time}s · ${item.name}`, item.id)));
    if (markers().some(item => item.id === prior)) marker.value = prior;
    $('save-marker').disabled = !project.scenes.length;
    syncMarker();
  }
  async function run(action, fields) {
    if (pending) return;
    pending = true;
    try {
      const ok = await request(action, fields);
      $('timeline-error').hidden = ok;
      if (ok) refresh();
      else $('timeline-error').textContent = $('status').textContent;
    } finally { pending = false; }
  }
  $('open-timeline').addEventListener('click', () => { refresh(); $('timeline-error').hidden = true; dialog.showModal(); });
  $('timeline-close').addEventListener('click', () => dialog.close());
  $('timeline-set-duration').addEventListener('click', () => run('setTimelineDuration', { timelineDuration: $('timeline-duration').valueAsNumber }));
  $('capture-scene').addEventListener('click', () => run('captureScene', {
    name: $('scene-name').value.trim(), cueDuration: $('scene-fade').valueAsNumber, cueCurve: $('scene-curve').value
  }));
  marker.addEventListener('change', syncMarker);
  $('remove-marker').addEventListener('click', () => run('removeSceneMarker', { markerID: marker.value }));
  $('timeline-form').addEventListener('submit', event => {
    event.preventDefault();
    run('saveSceneMarker', { cueID: scene.value, markerID: marker.value || undefined, time: $('scene-time').valueAsNumber });
  });
}
