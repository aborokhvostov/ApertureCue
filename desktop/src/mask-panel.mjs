const $ = id => document.getElementById(id);
const box = [[0.15, 0.15], [0.85, 0.15], [0.85, 0.85], [0.15, 0.85]];
const point = ([x, y]) => ({ x, y });
const pair = ({ x, y }) => [x, y];
const scopeKey = scope => `${scope.kind}:${scope.id ?? ''}`;

function coordinates(rows) { return rows.map(row => row.join(' ')).join('\n'); }

function readCoordinates(text, width) {
  const rows = text.trim().split(/\r?\n/).filter(line => line.trim()).map(line => line.trim().split(/[\s,]+/).map(Number));
  if (rows.length < 3 || rows.length > 128 || rows.some(row => row.length !== width || row.some(n => !Number.isFinite(n)))) {
    throw new Error(`Enter 3–128 rows with ${width} finite coordinates each.`);
  }
  return rows;
}

export function installMaskPanel({ state, selected, request }) {
  const dialog = $('mask-panel'), scopeField = $('mask-scope'), item = $('mask-item'), shape = $('mask-shape');
  const text = $('mask-coordinates'), form = $('mask-form'), space = $('mask-space'), remove = $('mask-remove');
  let selectedShape, pending = false;
  const currentScope = () => state().maskScopes.find(scope => scopeKey(scope) === scopeField.value);

  function error(message = '') {
    $('mask-error').textContent = message;
    $('mask-error').hidden = !message;
  }

  function configureShape() {
    selectedShape = shape.value;
    $('mask-format').textContent = selectedShape === 'bezier'
      ? 'One node per line. Enter anchor X Y, incoming X Y, outgoing X Y. The contour closes automatically.'
      : 'One vertex per line. Enter X Y in the selected coordinate space. The polygon closes automatically.';
  }

  function configureMask() {
    const scope = currentScope();
    const mask = scope.masks.find(candidate => candidate.id === item.value);
    $('mask-name').value = mask?.name ?? 'Mask';
    $('mask-enabled').checked = mask?.enabled ?? true;
    $('mask-invert').checked = mask?.settings.inverted ?? false;
    $('mask-feather').value = mask?.settings.feather ?? 0;
    space.value = mask?.settings.space ?? (scope.kind === 'global' ? 'outputCanvas' : 'sourceUV');
    space.disabled = scope.kind === 'global';
    shape.value = mask?.curve ? 'bezier' : 'polygon';
    text.value = coordinates(mask?.curve ? mask.curve.nodes.map(node => [...pair(node.anchor), ...pair(node.incoming), ...pair(node.outgoing)])
      : mask ? mask.points.map(pair) : box);
    const limited = !mask && scope.masks.length >= 8;
    $('mask-fields').disabled = !!scope.locked || limited;
    $('mask-save').disabled = !!scope.locked || limited;
    remove.disabled = !mask || !!scope.locked;
    configureShape();
    error(scope.locked ? 'This surface is locked.' : limited ? 'This scope already has eight masks.' : '');
  }

  function configureItems(id = '') {
    const scope = currentScope();
    item.replaceChildren(new Option('New mask', ''), ...scope.masks.map(mask => new Option(mask.name, mask.id)));
    item.value = scope.masks.some(mask => mask.id === id) ? id : '';
    configureMask();
  }

  $('open-masks').addEventListener('click', () => {
    const scopes = state().maskScopes;
    scopeField.replaceChildren(...scopes.map(scope => new Option(scope.kind === 'global' ? scope.name :
      `${scope.kind === 'group' ? 'Group' : 'Surface'} · ${scope.name}`, scopeKey(scope))));
    if (selected()) scopeField.value = `layer:${selected()}`;
    configureItems(currentScope().masks[0]?.id);
    dialog.showModal();
  });
  scopeField.addEventListener('change', () => configureItems(currentScope().masks[0]?.id));
  item.addEventListener('change', configureMask);
  $('mask-close').addEventListener('click', () => dialog.close());

  shape.addEventListener('change', () => {
    try {
      const rows = readCoordinates(text.value, selectedShape === 'bezier' ? 6 : 2);
      text.value = coordinates(shape.value === 'bezier' ? rows.map(row => [...row, ...row, ...row]) : rows.map(row => row.slice(0, 2)));
      configureShape();
      error();
    } catch (failure) { shape.value = selectedShape; error(failure.message); }
  });

  async function submit(action, data, id) {
    if (pending) return;
    const scope = currentScope();
    pending = true;
    try {
      const ok = await request(action, { maskScope: scope.kind, surfaceID: scope.kind === 'layer' ? scope.id : undefined,
        groupID: scope.kind === 'group' ? scope.id : undefined, ...data });
      if (ok) configureItems(id);
      else error($('status').textContent);
    } finally { pending = false; }
  }

  form.addEventListener('submit', event => {
    event.preventDefault();
    try {
      const bezier = shape.value === 'bezier', rows = readCoordinates(text.value, bezier ? 6 : 2);
      const id = item.value || crypto.randomUUID().toUpperCase();
      const mask = { id, name: $('mask-name').value.trim(), enabled: $('mask-enabled').checked, points: rows.map(point),
        settings: { space: space.value, inverted: $('mask-invert').checked, feather: $('mask-feather').valueAsNumber } };
      if (!mask.name) throw new Error('Enter a name for the mask.');
      if (bezier) mask.curve = { nodes: rows.map(row => ({ anchor: point(row), incoming: point(row.slice(2)), outgoing: point(row.slice(4)) })) };
      submit('saveMask', { mask }, id);
    } catch (failure) { error(failure.message); }
  });
  remove.addEventListener('click', () => submit('removeMask', { maskID: item.value }, ''));
}
