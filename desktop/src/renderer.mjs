import { linkProgram } from './gl-program.mjs';
import { OBJPass } from './obj-pass.mjs';

const vertexSource = `#version 300 es
uniform vec2 corners[4];
out vec2 canvasPoint;
void main() {
  canvasPoint = corners[gl_VertexID];
  gl_Position = vec4(canvasPoint.x * 2.0 - 1.0, 1.0 - canvasPoint.y * 2.0, 0.0, 1.0);
}`;

const maskSource = `
uniform int maskCount;
uniform vec4 maskStyle[9];
uniform vec4 maskRect[9];
uniform sampler2D maskPoints;
uniform mat3 maskInverse;

vec2 maskPoint(int index) {
  return texelFetch(maskPoints, ivec2(index % 256, index / 256), 0).rg;
}

float maskCoverage(vec2 uv, vec2 screen) {
  float alpha = 1.0;
  for (int k = 0; k < maskCount; ++k) {
    vec4 style = maskStyle[k];
    int flags = int(style.w), count = int(style.x), offset = int(style.y);
    vec2 p = screen;
    if ((flags & 1) == 0) {
      vec3 q = maskInverse * vec3(uv, 1.0);
      p = q.xy / q.z;
    }
    if (any(isnan(p)) || any(isinf(p))) return 0.0;
    bool inside = false;
    float distance = 1e20;
    if ((flags & 8) != 0) {
      vec4 bounds = maskRect[k];
      vec2 d = max(bounds.xy - p, p - bounds.zw);
      float edge = max(d.x, d.y);
      inside = edge <= 0.0;
      distance = inside ? -edge : length(max(d, 0.0));
    } else {
      vec2 b = maskPoint(offset + count - 1);
      for (int i = 0; i < count; ++i) {
        vec2 a = maskPoint(offset + i), edge = b - a;
        float squared = dot(edge, edge);
        float t = squared > 0.0 ? clamp(dot(p - a, edge) / squared, 0.0, 1.0) : 0.0;
        distance = min(distance, length(p - a - t * edge));
        if ((a.y > p.y) != (b.y > p.y) && p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x) inside = !inside;
        b = a;
      }
    }
    inside = inside || distance == 0.0;
    bool inverted = (flags & 2) != 0;
    float signedDistance = (inside != inverted) ? distance : -distance;
    float coverage = (flags & 4) != 0 ? (inside != inverted ? 1.0 : 0.0)
      : clamp(signedDistance / max(fwidth(signedDistance), 1e-7) + 0.5, 0.0, 1.0);
    float soft = style.z > 0.0 ? smoothstep(0.0, style.z, max(signedDistance, 0.0)) : 1.0;
    alpha *= coverage * soft;
  }
  return alpha;
}`;

const fragmentSource = `#version 300 es
precision highp float;
precision highp int;
in vec2 canvasPoint;
out vec4 pixel;
uniform mat3 worldToLocal;
uniform mat3 localToSource;
uniform sampler2D image;
uniform sampler2D incomingImage;
uniform float incomingWeight;
uniform sampler2D stroke;
uniform vec3 color;
uniform vec2 triangle[3];
uniform int kind;
uniform int generator;
uniform int strokeCount;
uniform float strokeWidth;
uniform float opacity;
uniform float gamma;
uniform float brightness;
uniform float feather;
uniform bool useImage;
${maskSource}

float cross2(vec2 a, vec2 b) { return a.x*b.y - a.y*b.x; }
vec2 project(mat3 matrix, vec2 point) {
  vec3 q = matrix * vec3(point, 1.0);
  return q.xy / q.z;
}

void main() {
  vec2 local = project(worldToLocal, canvasPoint);
  float border = min(min(local.x, 1.0 - local.x), min(local.y, 1.0 - local.y));
  vec2 samplePoint = local;
  if (border < -0.0001) discard;
  if (kind == 1) {
    float a = cross2(triangle[1] - triangle[0], local - triangle[0]);
    float b = cross2(triangle[2] - triangle[1], local - triangle[1]);
    float c = cross2(triangle[0] - triangle[2], local - triangle[2]);
    if (min(a, min(b,c)) < 0.0 && max(a, max(b,c)) > 0.0) discard;
  } else if (kind == 2 && length(local - 0.5) > 0.5) discard;
  else if (kind == 3) {
    vec2 scale = vec2(16.0 / 9.0,1.0), p = local * scale;
    float closest = 1000.0;
    for (int i = 0; i < 256; ++i) {
      if (i + 1 >= strokeCount) break;
      vec4 segment = texelFetch(stroke, ivec2(i * 2, 0), 0);
      vec3 range = texelFetch(stroke, ivec2(i * 2 + 1, 0), 0).rgb;
      float t = clamp(dot(p - segment.xy, segment.zw) / range.z, 0.0, 1.0);
      vec2 delta = p - segment.xy - (t * range.z) * segment.zw;
      float distance = length(delta);
      if (distance < closest) {
        closest = distance;
        samplePoint = vec2(range.x + t * range.y, clamp(0.5 + cross2(segment.zw, delta) / strokeWidth, 0.0, 1.0));
      }
    }
    border = min(border, strokeWidth / 2.0 - closest);
  }

  float shapeCoverage = kind == 3 ? clamp(border / max(fwidth(border), 1e-7) + 0.5, 0.0, 1.0) : 1.0;
  if (shapeCoverage == 0.0) discard;
  vec2 uv = project(localToSource, samplePoint);
  if (any(isnan(uv)) || any(isinf(uv)) || any(lessThan(uv, vec2(0.0))) || any(greaterThan(uv, vec2(1.0)))) discard;
  vec4 texel;
  if (useImage) {
    texel = texture(image, uv);
    if (incomingWeight > 0.0) {
      vec4 other = texture(incomingImage, uv);
      texel = mix(vec4(texel.rgb * texel.a, texel.a), vec4(other.rgb * other.a, other.a), incomingWeight);
      if (texel.a > 1e-8) texel.rgb /= texel.a;
    }
  }
  else if (generator == 1) texel = vec4(uv.x, uv.y, 1.0 - uv.x, 1.0);
  else if (generator == 2) texel = vec4(1.0);
  else if (generator == 3) {
    vec2 grid = fract(uv * 10.0);
    texel = vec4(vec3(min(grid.x, grid.y) < 0.035 ? 1.0 : 0.12), 1.0);
  } else {
    float checker = mod(floor(uv.x * 12.0) + floor(uv.y * 12.0), 2.0);
    texel = vec4(vec3(mix(0.18, 0.86, checker)), 1.0);
  }
  vec3 tinted = clamp(texel.rgb * color * brightness, 0.0, 1.0);
  if (gamma != 1.0) tinted = pow(tinted, vec3(1.0 / gamma));
  float alpha = texel.a * opacity * shapeCoverage * maskCoverage(uv, canvasPoint) * (feather > 0.0 ? smoothstep(0.0, feather, border) : 1.0);
  pixel = vec4(tinted * alpha, alpha);
}`;

const postSource = `#version 300 es
precision highp float;
precision highp int;
in vec2 canvasPoint;
out vec4 pixel;
uniform sampler2D image;
uniform float opacity;
${maskSource}
void main() {
  vec4 premul = texture(image, vec2(canvasPoint.x, 1.0 - canvasPoint.y));
  pixel = premul * opacity * maskCoverage(canvasPoint, canvasPoint);
}`;

function columnMajor(m) { return [m[0], m[3], m[6], m[1], m[4], m[7], m[2], m[5], m[8]]; }
const identity = [1, 0, 0, 0, 1, 0, 0, 0, 1];
const fullFrame = [0, 0, 1, 0, 1, 1, 0, 1];
const shapeCodes = { quad: 0, triangle: 1, ellipse: 2, line: 3, bezier: 3 };
const generatorCodes = { checker: 0, gradient: 1, solid: 2, grid: 3 };

export class ProjectRenderer {
  constructor(canvas) {
    this.canvas = canvas;
    const gl = this.gl = canvas.getContext('webgl2', { alpha: false, antialias: false, preserveDrawingBuffer: true });
    if (!gl) throw new Error('This desktop session could not initialize WebGL 2.');
    const maskUniforms = ['corners', 'image', 'opacity', 'maskCount', 'maskStyle[0]', 'maskRect[0]', 'maskPoints', 'maskInverse'];
    this.layerPass = this.program(fragmentSource, [...maskUniforms, 'worldToLocal', 'localToSource', 'stroke', 'color', 'triangle',
      'kind', 'generator', 'strokeCount', 'strokeWidth', 'gamma', 'brightness', 'feather', 'useImage', 'incomingImage', 'incomingWeight']);
    this.postPass = this.program(postSource, maskUniforms);
    gl.useProgram(this.layerPass.handle);
    gl.uniform1i(this.layerPass.u.stroke, 1);
    gl.uniform1i(this.layerPass.u.incomingImage, 3);
    this.white = this.texture();
    this.black = this.texture([0, 0, 0, 255]);
    this.transparent = this.texture([0, 0, 0, 0]);
    this.strokes = new Map();
    this.masks = new Map();
    this.uploadedSizes = new WeakMap();
    this.targets = [];
    gl.enable(gl.BLEND);
    gl.clearColor(0, 0, 0, 1);
  }

  program(fragment, names) {
    const gl = this.gl, handle = linkProgram(gl, vertexSource, fragment);
    gl.useProgram(handle);
    const u = Object.fromEntries(names.map(name => [name, gl.getUniformLocation(handle, name)]));
    gl.uniform1i(u.image, 0);
    gl.uniform1i(u.maskPoints, 2);
    return { handle, u };
  }

  texture(color = [255, 255, 255, 255]) {
    const gl = this.gl;
    gl.activeTexture(gl.TEXTURE0);
    const texture = gl.createTexture();
    gl.bindTexture(gl.TEXTURE_2D, texture);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, 1, 1, 0, gl.RGBA, gl.UNSIGNED_BYTE, new Uint8Array(color));
    return texture;
  }

  upload(texture, element) {
    const gl = this.gl;
    const width = element.videoWidth || element.naturalWidth || element.width;
    const height = element.videoHeight || element.naturalHeight || element.height;
    const oldSize = this.uploadedSizes.get(texture);
    gl.activeTexture(gl.TEXTURE0);
    gl.bindTexture(gl.TEXTURE_2D, texture);
    if (oldSize?.width === width && oldSize?.height === height) {
      gl.texSubImage2D(gl.TEXTURE_2D, 0, 0, 0, gl.RGBA, gl.UNSIGNED_BYTE, element);
    } else {
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, element);
      this.uploadedSizes.set(texture, { width, height });
    }
  }

  forget(texture) { this.gl.deleteTexture(texture); }

  prepare(layers, groups, globalMasks, model) {
    const gl = this.gl;
    if (model || this.obj) {
      this.obj ??= new OBJPass(gl);
      this.obj.prepare(model);
    }
    for (const mask of this.masks.values()) gl.deleteTexture(mask.texture);
    this.masks.clear();
    for (const [id, group] of Object.entries(groups)) this.prepareMasks(`group:${id}`, group.masks);
    this.prepareMasks('global', globalMasks);
    this.layerSignature = null;
    this.prepareLayers(layers);
  }

  prepareLayers(layers) {
    const gl = this.gl;
    const signature = JSON.stringify(layers.map(({ id, stroke, masks }) => [id, stroke, masks]));
    if (signature === this.layerSignature) return;
    this.layerSignature = signature;
    for (const texture of this.strokes.values()) gl.deleteTexture(texture);
    this.strokes.clear();
    for (const key of this.masks.keys()) {
      if (key === 'global' || key.startsWith('group:')) continue;
      gl.deleteTexture(this.masks.get(key).texture);
      this.masks.delete(key);
    }
    for (const layer of layers) this.prepareMasks(layer.id, layer.masks);
    gl.activeTexture(gl.TEXTURE1);
    for (const layer of layers) {
      if (!layer.stroke.length) continue;
      const segments = layer.stroke.slice(1).map((b, index) => {
        const a = layer.stroke[index], dx = (b.x - a.x) * (16 / 9), dy = b.y - a.y, length = Math.hypot(dx, dy);
        return { x: a.x * (16 / 9), y: a.y, dx: dx / length, dy: dy / length, length };
      });
      const total = segments.reduce((sum, segment) => sum + segment.length, 0);
      let distance = 0;
      const packed = new Float32Array(segments.flatMap(({ x, y, dx, dy, length }) => {
        const row = [x, y, dx, dy, distance / total, length / total, length, 0];
        distance += length;
        return row;
      }));
      const texture = gl.createTexture();
      gl.bindTexture(gl.TEXTURE_2D, texture);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA32F, segments.length * 2, 1, 0, gl.RGBA, gl.FLOAT, packed);
      this.strokes.set(layer.id, texture);
    }
  }

  prepareMasks(key, masks) {
    if (!masks.length) return;
    const gl = this.gl, style = [], coordinates = [], rectangles = [];
    for (const { contour, settings, legacy } of masks) {
      const rectangle = contour.length === 4 && contour.every((point, i) => {
        const next = contour[(i + 1) % 4];
        return (point.x === next.x) !== (point.y === next.y);
      });
      const bounds = rectangle ? [Math.min(...contour.map(point => point.x)), Math.min(...contour.map(point => point.y)),
        Math.max(...contour.map(point => point.x)), Math.max(...contour.map(point => point.y))] : [0, 0, 0, 0];
      rectangles.push(...bounds);
      const flags = Number(settings.space === 'outputCanvas') | (Number(settings.inverted) << 1) | (Number(legacy) << 2) |
        (Number(rectangle) << 3);
      style.push(contour.length, coordinates.length / 2, settings.feather, flags);
      if (!rectangle) for (const point of contour) coordinates.push(point.x, point.y);
    }
    const rows = Math.max(1, Math.ceil(coordinates.length / 512)), flat = new Float32Array(rows * 512);
    flat.set(coordinates);
    const texture = gl.createTexture();
    gl.activeTexture(gl.TEXTURE2);
    gl.bindTexture(gl.TEXTURE_2D, texture);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RG32F, 256, rows, 0, gl.RG, gl.FLOAT, flat);
    this.masks.set(key, { texture, style, rectangles, count: masks.length });
  }

  bindMasks(u, key, inverse = identity) {
    const gl = this.gl, mask = this.masks.get(key);
    gl.activeTexture(gl.TEXTURE2);
    gl.bindTexture(gl.TEXTURE_2D, mask?.texture ?? this.white);
    gl.uniform1i(u.maskCount, mask?.count ?? 0);
    if (!mask) return;
    gl.uniform4fv(u['maskStyle[0]'], mask.style);
    gl.uniform4fv(u['maskRect[0]'], mask.rectangles);
    gl.uniformMatrix3fv(u.maskInverse, false, columnMajor(inverse));
  }

  blend(mode) {
    const gl = this.gl;
    const src = mode === 'multiply' ? gl.DST_COLOR : gl.ONE;
    const dst = mode === 'add' ? gl.ONE : mode === 'screen' ? gl.ONE_MINUS_SRC_COLOR : gl.ONE_MINUS_SRC_ALPHA;
    gl.blendFuncSeparate(src, dst, gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
  }

  intermediate(depth, modelDepth = false) {
    const gl = this.gl, { width, height } = this.canvas;
    let target = this.targets[depth];
    let needsCheck = !target;
    if ((depth + 1 + Number(modelDepth || this.targets[0]?.depth != null)) * width * height > 67108864) {
      throw new Error('The composition exceeds the intermediate texture budget.');
    }
    if (!target) {
      const texture = this.texture();
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, width, height, 0, gl.RGBA, gl.UNSIGNED_BYTE, null);
      const framebuffer = gl.createFramebuffer();
      gl.bindFramebuffer(gl.FRAMEBUFFER, framebuffer);
      gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, texture, 0);
      target = { framebuffer, texture };
    }
    gl.bindFramebuffer(gl.FRAMEBUFFER, target.framebuffer);
    if (modelDepth && !target.depth) {
      needsCheck = true;
      target.depth = gl.createRenderbuffer();
      gl.bindRenderbuffer(gl.RENDERBUFFER, target.depth);
      gl.renderbufferStorage(gl.RENDERBUFFER, gl.DEPTH_COMPONENT24, width, height);
      gl.framebufferRenderbuffer(gl.FRAMEBUFFER, gl.DEPTH_ATTACHMENT, gl.RENDERBUFFER, target.depth);
    }
    if (needsCheck && gl.checkFramebufferStatus(gl.FRAMEBUFFER) !== gl.FRAMEBUFFER_COMPLETE) {
      if (target.depth) gl.deleteRenderbuffer(target.depth);
      gl.deleteFramebuffer(target.framebuffer);
      gl.deleteTexture(target.texture);
      delete this.targets[depth];
      throw new Error('Could not allocate an intermediate composition buffer.');
    }
    return this.targets[depth] = target;
  }

  composite(texture, opacity, mode, masks, inverse) {
    const gl = this.gl, { handle, u } = this.postPass;
    gl.useProgram(handle);
    gl.activeTexture(gl.TEXTURE0);
    gl.bindTexture(gl.TEXTURE_2D, texture);
    gl.uniform2fv(u.corners, fullFrame);
    gl.uniform1f(u.opacity, opacity);
    this.bindMasks(u, masks, inverse);
    this.blend(mode);
    gl.drawArrays(gl.TRIANGLE_FAN, 0, 4);
  }

  drawLayer(layer, textureFor, maskKey) {
    const gl = this.gl, { handle, u } = this.layerPass;
    const media = layer.assetID ? textureFor(layer.assetID) : null;
    if (layer.assetID && !media) return;
    gl.useProgram(handle);
    gl.activeTexture(gl.TEXTURE0);
    gl.bindTexture(gl.TEXTURE_2D, media?.first ?? this.white);
    gl.activeTexture(gl.TEXTURE1);
    gl.bindTexture(gl.TEXTURE_2D, this.strokes.get(layer.id) || this.white);
    gl.activeTexture(gl.TEXTURE3);
    gl.bindTexture(gl.TEXTURE_2D, media?.second ?? this.white);
    gl.uniform1f(u.incomingWeight, media?.weight ?? 0);
    gl.uniform1i(u.useImage, !!media);
    gl.uniform2fv(u.corners, layer.output.flatMap(point => [point.x, point.y]));
    gl.uniformMatrix3fv(u.worldToLocal, false, columnMajor(layer.outputInverse));
    gl.uniformMatrix3fv(u.localToSource, false, columnMajor(layer.source));
    gl.uniform2fv(u.triangle, layer.triangle.flatMap(point => [point.x, point.y]));
    gl.uniform3fv(u.color, layer.color);
    gl.uniform1i(u.kind, shapeCodes[layer.shape] ?? 0);
    gl.uniform1i(u.generator, generatorCodes[layer.generator] ?? 0);
    gl.uniform1i(u.strokeCount, layer.stroke.length);
    gl.uniform1f(u.strokeWidth, layer.strokeWidth);
    for (const key of ['opacity', 'brightness', 'gamma', 'feather']) gl.uniform1f(u[key], layer[key]);
    this.bindMasks(u, maskKey);
    this.blend(layer.blendMode);
    gl.drawArrays(gl.TRIANGLE_FAN, 0, 4);
  }

  draw(layers, textureFor, groups, inspectSource, output) {
    const gl = this.gl, { width, height } = this.canvas;
    if (width !== this.width || height !== this.height) {
      for (const target of this.targets) {
        if (!target) continue;
        const { texture, framebuffer, depth } = target;
        gl.deleteFramebuffer(framebuffer);
        gl.deleteTexture(texture);
        if (depth) gl.deleteRenderbuffer(depth);
      }
      this.targets = [];
      this.width = width; this.height = height;
    }
    gl.viewport(0, 0, width, height);
    const useGlobal = !inspectSource && this.masks.has('global');
    const model = !inspectSource && this.obj?.model?.scene;
    const renderModel = !!model && (!model.outputID || model.outputID === output);
    const useFrame = useGlobal || renderModel;
    const visible = layers.filter(layer => layer.enabled && layer.opacity > 0 && !layer.unsupported);
    const clear = (framebuffer, alpha) => {
      gl.bindFramebuffer(gl.FRAMEBUFFER, framebuffer);
      gl.clearColor(0, 0, 0, alpha);
      gl.clear(gl.COLOR_BUFFER_BIT);
    };
    const visit = (start, end, level, framebuffer) => {
      for (let index = start; index < end;) {
        const layer = visible[index];
        const id = inspectSource ? null : layer.ancestry[level];
        if (!id) {
          this.drawLayer(layer, textureFor, inspectSource ? null : layer.id);
          index++;
          continue;
        }
        let stop = index + 1;
        while (stop < end && visible[stop].ancestry[level] === id) stop++;
        const group = groups[id];
        const target = this.intermediate(level + Number(useFrame));
        clear(target.framebuffer, 0);
        visit(index, stop, level + 1, target.framebuffer);
        gl.bindFramebuffer(gl.FRAMEBUFFER, framebuffer);
        this.composite(target.texture, group.opacity, group.blendMode, `group:${id}`, group.inverse);
        index = stop;
      }
    };
    try {
      const frame = useFrame ? this.intermediate(0, renderModel) : null;
      clear(frame?.framebuffer ?? null, 1);
      visit(0, visible.length, 0, frame?.framebuffer ?? null);
      if (renderModel) this.obj.draw(model.mediaID ? textureFor(model.mediaID) : null, this.white);
      if (frame) {
        clear(null, 1);
        this.composite(frame.texture, 1, 'normal', useGlobal ? 'global' : null);
      }
    } catch (error) {
      clear(null, 1);
      throw error;
    }
  }
}
