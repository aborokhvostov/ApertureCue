const vertexSource = `#version 300 es
uniform vec2 corners[4];
out vec2 canvasPoint;
void main() {
  canvasPoint = corners[gl_VertexID];
  gl_Position = vec4(canvasPoint.x * 2.0 - 1.0, 1.0 - canvasPoint.y * 2.0, 0.0, 1.0);
}`;

const fragmentSource = `#version 300 es
precision highp float;
precision highp int;
in vec2 canvasPoint;
out vec4 pixel;
uniform mat3 worldToLocal;
uniform mat3 localToSource;
uniform sampler2D image;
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

float cross2(vec2 a, vec2 b) { return a.x*b.y - a.y*b.x; }
vec2 project(mat3 matrix, vec2 point) {
  vec3 q = matrix * vec3(point, 1.0);
  return q.xy / q.z;
}

void main() {
  vec2 local = project(worldToLocal, canvasPoint);
  float border = min(min(local.x, 1.0 - local.x), min(local.y, 1.0 - local.y));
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
      vec2 a = texelFetch(stroke, ivec2(i, 0), 0).rg * scale;
      vec2 b = texelFetch(stroke, ivec2(i + 1, 0), 0).rg * scale;
      vec2 line = b - a;
      float t = clamp(dot(p-a,line) / max(1e-12, dot(line,line)), 0.0, 1.0);
      closest = min(closest, length(p - a - t * line));
    }
    if (closest > strokeWidth / 2.0) discard;
  }

  vec2 uv = project(localToSource, local);
  vec4 texel;
  if (useImage) texel = texture(image, uv);
  else if (generator == 1) texel = vec4(uv.x, uv.y, 1.0 - uv.x, 1.0);
  else if (generator == 2) texel = vec4(1.0);
  else if (generator == 3) {
    vec2 grid = fract(uv * 10.0);
    texel = vec4(vec3(min(grid.x, grid.y) < 0.035 ? 1.0 : 0.12), 1.0);
  } else {
    float checker = mod(floor(uv.x * 12.0) + floor(uv.y * 12.0), 2.0);
    texel = vec4(vec3(mix(0.18, 0.86, checker)), 1.0);
  }
  vec3 tinted = pow(clamp(texel.rgb * color * brightness, 0.0, 1.0), vec3(1.0 / gamma));
  float alpha = texel.a * opacity * (feather > 0.0 ? smoothstep(0.0, feather, border) : 1.0);
  pixel = vec4(tinted * alpha, alpha);
}`;

function build(gl, type, source) {
  const shader = gl.createShader(type);
  gl.shaderSource(shader, source);
  gl.compileShader(shader);
  if (!gl.getShaderParameter(shader, gl.COMPILE_STATUS)) throw new Error(gl.getShaderInfoLog(shader));
  return shader;
}

function columnMajor(m) { return [m[0], m[3], m[6], m[1], m[4], m[7], m[2], m[5], m[8]]; }
const shapeCodes = { quad: 0, triangle: 1, ellipse: 2, line: 3, bezier: 3 };
const generatorCodes = { checker: 0, gradient: 1, solid: 2, grid: 3 };

export class ProjectRenderer {
  constructor(canvas) {
    this.canvas = canvas;
    const gl = this.gl = canvas.getContext('webgl2', { alpha: false, antialias: false, preserveDrawingBuffer: true });
    if (!gl) throw new Error('This desktop session could not initialize WebGL 2.');
    const program = gl.createProgram();
    gl.attachShader(program, build(gl, gl.VERTEX_SHADER, vertexSource));
    gl.attachShader(program, build(gl, gl.FRAGMENT_SHADER, fragmentSource));
    gl.linkProgram(program);
    if (!gl.getProgramParameter(program, gl.LINK_STATUS)) throw new Error(gl.getProgramInfoLog(program));
    gl.useProgram(program);
    this.uniforms = Object.fromEntries(['corners', 'worldToLocal', 'localToSource', 'image', 'stroke', 'color', 'triangle',
      'kind', 'generator', 'strokeCount', 'strokeWidth', 'opacity', 'gamma', 'brightness', 'feather', 'useImage'].map(
      name => [name, gl.getUniformLocation(program, name)]));
    gl.uniform1i(this.uniforms.image, 0);
    gl.uniform1i(this.uniforms.stroke, 1);
    this.white = this.texture();
    this.strokes = new Map();
    gl.enable(gl.BLEND);
    gl.clearColor(0, 0, 0, 1);
  }

  texture() {
    const gl = this.gl;
    gl.activeTexture(gl.TEXTURE0);
    const texture = gl.createTexture();
    gl.bindTexture(gl.TEXTURE_2D, texture);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, 1, 1, 0, gl.RGBA, gl.UNSIGNED_BYTE, new Uint8Array([255, 255, 255, 255]));
    return texture;
  }

  upload(texture, element) {
    const gl = this.gl;
    gl.activeTexture(gl.TEXTURE0);
    gl.bindTexture(gl.TEXTURE_2D, texture);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, element);
  }

  forget(texture) { this.gl.deleteTexture(texture); }

  prepare(layers) {
    const gl = this.gl;
    for (const texture of this.strokes.values()) gl.deleteTexture(texture);
    this.strokes.clear();
    gl.activeTexture(gl.TEXTURE1);
    for (const layer of layers) {
      if (!layer.stroke.length) continue;
      const texture = gl.createTexture();
      gl.bindTexture(gl.TEXTURE_2D, texture);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RG32F, layer.stroke.length, 1, 0,
        gl.RG, gl.FLOAT, new Float32Array(layer.stroke.flatMap(point => [point.x, point.y])));
      this.strokes.set(layer.id, texture);
    }
  }

  draw(layers, textureFor) {
    const gl = this.gl, u = this.uniforms;
    gl.viewport(0, 0, this.canvas.width, this.canvas.height);
    gl.clear(gl.COLOR_BUFFER_BIT);
    for (const layer of layers) {
      if (!layer.enabled || layer.opacity <= 0 || layer.unsupported) continue;
      const texture = layer.assetID ? textureFor(layer.assetID) : null;
      if (layer.assetID && !texture) continue;
      gl.activeTexture(gl.TEXTURE0);
      gl.bindTexture(gl.TEXTURE_2D, texture || this.white);
      gl.activeTexture(gl.TEXTURE1);
      gl.bindTexture(gl.TEXTURE_2D, this.strokes.get(layer.id) || this.white);
      gl.uniform1i(u.useImage, !!texture);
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
      const src = layer.blendMode === 'multiply' ? gl.DST_COLOR : gl.ONE;
      const dst = layer.blendMode === 'add' ? gl.ONE : layer.blendMode === 'screen' ? gl.ONE_MINUS_SRC_COLOR : gl.ONE_MINUS_SRC_ALPHA;
      gl.blendFuncSeparate(src, dst, gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
      gl.drawArrays(gl.TRIANGLE_FAN, 0, 4);
    }
  }
}
