import { linkProgram } from './gl-program.mjs';

const vertex = `#version 300 es
layout(location=0) in vec3 position;
layout(location=1) in vec2 sourceUV;
layout(location=2) in vec3 normal;
layout(location=3) in vec3 faceNormal;
uniform mat4 clip;
out vec2 uv;
out vec3 surfaceNormal;
flat out vec3 fallbackNormal;
void main() {
  gl_Position = clip * vec4(position, 1.0);
  uv = sourceUV;
  surfaceNormal = normal;
  fallbackNormal = faceNormal;
}`;

const fragment = `#version 300 es
precision highp float;
in vec2 uv;
in vec3 surfaceNormal;
flat in vec3 fallbackNormal;
uniform sampler2D material;
uniform sampler2D incomingMaterial;
uniform float incomingWeight;
uniform bool textured;
uniform vec3 light;
uniform vec2 levels;
out vec4 pixel;
void main() {
  vec3 rgb;
  if (textured) {
    vec4 sampleColor = texture(material, uv);
    if (incomingWeight > 0.0) {
      vec4 other = texture(incomingMaterial, uv);
      sampleColor = mix(vec4(sampleColor.rgb * sampleColor.a, sampleColor.a), vec4(other.rgb * other.a, other.a), incomingWeight);
      if (sampleColor.a > 1e-8) sampleColor.rgb /= sampleColor.a;
    }
    if (sampleColor.a < 0.5) discard;
    rgb = sampleColor.rgb;
  } else {
    vec2 cell = floor(clamp(uv, 0.0, 1.0) * 12.0);
    rgb = vec3(mod(cell.x + cell.y, 2.0) < 0.5 ? 0.25 : 0.78);
  }
  vec3 n = dot(surfaceNormal, surfaceNormal) > 1e-8 ? normalize(surfaceNormal) : fallbackNormal;
  float gain = clamp(levels.x + levels.y * max(dot(n, light), 0.0), 0.0, 1.0);
  pixel = vec4(rgb * gain, 1.0);
}`;

const xyz = p => [p.x, p.y, p.z];
const difference = (a, b) => [a.x - b.x, a.y - b.y, a.z - b.z];
const cross = ([x, y, z], [u, v, w]) => [y*w - z*v, z*u - x*w, x*v - y*u];
const unit = vector => {
  const length = Math.hypot(...vector);
  return vector.map(value => value / length);
};
const defaultUV = [[0, 0], [1, 0], [0, 1]];

export class OBJPass {
  constructor(gl) {
    this.gl = gl;
    this.program = linkProgram(gl, vertex, fragment);
    this.u = Object.fromEntries(['clip', 'material', 'incomingMaterial', 'incomingWeight', 'textured', 'light', 'levels']
      .map(name => [name, gl.getUniformLocation(this.program, name)]));
    this.buffer = gl.createBuffer();
    this.vao = gl.createVertexArray();
    gl.bindVertexArray(this.vao);
    gl.bindBuffer(gl.ARRAY_BUFFER, this.buffer);
    for (const [index, size, offset] of [[0, 3, 0], [1, 2, 3], [2, 3, 5], [3, 3, 8]]) {
      gl.enableVertexAttribArray(index);
      gl.vertexAttribPointer(index, size, gl.FLOAT, false, 44, offset * 4);
    }
    gl.bindVertexArray(null);
  }

  prepare(model) {
    const gl = this.gl;
    this.model = model;
    gl.bindBuffer(gl.ARRAY_BUFFER, this.buffer);
    if (!model) { gl.bufferData(gl.ARRAY_BUFFER, 0, gl.STATIC_DRAW); return; }
    const { vertices, indices } = model.scene.mesh;
    const packed = new Float32Array(indices.length * 11);
    for (let i = 0; i < indices.length; i += 3) {
      const face = [vertices[indices[i]], vertices[indices[i + 1]], vertices[indices[i + 2]]];
      const a = face[0].position;
      const flat = unit(cross(difference(face[1].position, a), difference(face[2].position, a)));
      const hasUV = face.every(vertex => vertex.uv);
      face.forEach((vertex, corner) => {
        const uv = hasUV ? [vertex.uv.x, 1 - vertex.uv.y] : defaultUV[corner];
        packed.set([...difference(vertex.position, model.origin), ...uv,
          ...(vertex.normal ? unit(xyz(vertex.normal)) : flat), ...flat], (i + corner) * 11);
      });
    }
    gl.bufferData(gl.ARRAY_BUFFER, packed, gl.STATIC_DRAW);
  }

  draw(media, white) {
    const gl = this.gl, { u, model } = this;
    const { lighting, mesh } = model.scene;
    gl.useProgram(this.program);
    gl.bindVertexArray(this.vao);
    gl.activeTexture(gl.TEXTURE0);
    gl.bindTexture(gl.TEXTURE_2D, media?.first ?? white);
    gl.activeTexture(gl.TEXTURE3);
    gl.bindTexture(gl.TEXTURE_2D, media?.second ?? white);
    gl.uniform1i(u.material, 0);
    gl.uniform1i(u.incomingMaterial, 3);
    gl.uniform1f(u.incomingWeight, media?.weight ?? 0);
    gl.uniform1i(u.textured, !!media);
    gl.uniformMatrix4fv(u.clip, false, model.clip);
    gl.uniform3fv(u.light, xyz(model.light));
    gl.uniform2f(u.levels, lighting?.enabled ? lighting.ambient : 1, lighting?.enabled ? lighting.diffuse : 0);
    gl.disable(gl.BLEND);
    gl.enable(gl.DEPTH_TEST);
    gl.clear(gl.DEPTH_BUFFER_BIT);
    gl.drawArrays(gl.TRIANGLES, 0, mesh.indices.length);
    gl.disable(gl.DEPTH_TEST);
    gl.enable(gl.BLEND);
    gl.bindVertexArray(null);
  }
}
