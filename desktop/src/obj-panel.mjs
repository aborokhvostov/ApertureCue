const $ = id => document.getElementById(id);
const axes = ['x', 'y', 'z'];

function fields(container, schema) {
  const controls = {};
  container.replaceChildren(...schema.map(([key, title, components]) => {
    const row = document.createElement('label');
    const label = document.createElement('span');
    label.textContent = title;
    row.append(label);
    row.style.setProperty('--components', components.length);
    controls[key] = components.map(axis => {
      const input = document.createElement('input');
      input.type = 'number'; input.step = 'any'; input.required = true;
      input.setAttribute('aria-label', `${title}${axis ? ` ${axis.toUpperCase()}` : ''}`);
      row.append(input);
      return input;
    });
    return row;
  }));
  return {
    fill(data) {
      for (const [key, inputs] of Object.entries(controls)) inputs.forEach((input, i) => { input.value = inputs.length === 1 ? data[key] : data[key][axes[i]]; });
    },
    read() {
      return Object.fromEntries(Object.entries(controls).map(([key, inputs]) => [key, inputs.length === 1 ? inputs[0].valueAsNumber :
        Object.fromEntries(axes.map((axis, i) => [axis, inputs[i].valueAsNumber]))]));
    }
  };
}

export function installOBJPanel({ state, output, request }) {
  const dialog = $('obj-panel'), camera = fields($('obj-camera'), [['position', 'Position', axes], ['target', 'Target', axes],
    ['up', 'Up', axes], ['verticalFOV', 'Vertical FOV', ['']], ['aspect', 'Aspect ratio', ['']], ['near', 'Near clip', ['']], ['far', 'Far clip', ['']]]);
  const light = fields($('obj-light-fields'), [['direction', 'Light vector', axes], ['ambient', 'Ambient', ['']], ['diffuse', 'Diffuse', ['']]]);
  let pending = false;

  function error(message = '') {
    $('obj-error').textContent = message;
    $('obj-error').hidden = !message;
  }

  function fill() {
    const project = state(), scene = project.liveOBJ?.scene;
    $('obj-name').textContent = scene ? `${scene.name} · ${scene.mesh.indices.length / 3} triangles` : 'Load a Wavefront OBJ model.';
    $('obj-fields').hidden = $('obj-remove').hidden = $('obj-save').hidden = !scene;
    $('obj-fields').disabled = !scene;
    if (!scene) return;
    $('obj-texture').replaceChildren(new Option('Checker', ''), ...project.sources.filter(asset => ['image', 'sequence', 'video'].includes(asset.kind))
      .map(asset => new Option(asset.name, asset.id)), ...project.montages.map(montage => new Option(`Montage · ${montage.name}`, montage.id)));
    $('obj-texture').value = scene.mediaID ?? '';
    $('obj-output').replaceChildren(new Option('All outputs', ''), ...project.outputs.map(item => new Option(item.name, item.id)));
    $('obj-output').value = scene.outputID ?? '';
    camera.fill(scene.camera);
    const lighting = scene.lighting ?? { enabled: false, direction: { x: 0.4, y: 0.6, z: 1 }, ambient: 0.25, diffuse: 0.75 };
    $('obj-lighting').checked = lighting.enabled;
    light.fill(lighting);
  }

  async function change(action, values) {
    if (pending) return;
    pending = true;
    try {
      if (await request(action, values)) { error(); fill(); }
      else error($('status').textContent);
    } finally { pending = false; }
  }

  $('open-obj').addEventListener('click', () => { error(); fill(); dialog.showModal(); });
  $('obj-close').addEventListener('click', () => dialog.close());
  $('obj-import').addEventListener('click', () => change('importOBJ', { outputID: output() }));
  $('obj-remove').addEventListener('click', () => change('removeOBJ'));
  $('obj-form').addEventListener('submit', event => {
    event.preventDefault();
    change('configureOBJ', { camera: camera.read(), lighting: { ...light.read(), enabled: $('obj-lighting').checked },
      assetID: $('obj-texture').value || undefined, outputID: $('obj-output').value || undefined });
  });
}
