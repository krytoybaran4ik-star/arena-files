// Процедурные блочные модели: здания, стены, крепость, лагеря, ресурсы, деревья, бойцы.
// Каждая модель — одна слитая геометрия с цветами в вершинах (один draw call на объект).
import * as THREE from 'three';
import { mergeGeometries } from 'three/examples/jsm/utils/BufferGeometryUtils.js';
import { CITY_HALF } from '../game/data';
import type { BuildingType, ResType, TroopType } from '../game/types';

const _c = new THREE.Color();

export class GB {
  private parts: THREE.BufferGeometry[] = [];

  add(g: THREE.BufferGeometry, color: number, x: number, y: number, z: number, ry = 0, rx = 0): this {
    if (rx) g.rotateX(rx);
    if (ry) g.rotateY(ry);
    g.translate(x, y, z);
    const n = g.index ? g.toNonIndexed() : g;
    if (n !== g) g.dispose();
    n.deleteAttribute('uv');
    n.computeVertexNormals();
    const count = n.attributes.position.count;
    const col = new Float32Array(count * 3);
    _c.set(color);
    for (let i = 0; i < count; i++) {
      col[i * 3] = _c.r;
      col[i * 3 + 1] = _c.g;
      col[i * 3 + 2] = _c.b;
    }
    n.setAttribute('color', new THREE.BufferAttribute(col, 3));
    this.parts.push(n);
    return this;
  }

  /** Коробка: (x, y, z) — центр по горизонтали, y — низ. */
  box(w: number, h: number, d: number, color: number, x = 0, y = 0, z = 0, ry = 0, rx = 0): this {
    return this.add(new THREE.BoxGeometry(w, h, d), color, x, y + h / 2, z, ry, rx);
  }

  cyl(r1: number, r2: number, h: number, color: number, x = 0, y = 0, z = 0, seg = 8): this {
    return this.add(new THREE.CylinderGeometry(r1, r2, h, seg), color, x, y + h / 2, z);
  }

  /** Четырёхгранная пирамидальная крыша размером w×d. */
  roof(w: number, h: number, d: number, color: number, x = 0, y = 0, z = 0): this {
    const g = new THREE.ConeGeometry(Math.SQRT1_2, 1, 4, 1);
    g.rotateY(Math.PI / 4);
    g.scale(w, h, d);
    return this.add(g, color, x, y + h / 2, z);
  }

  build(): THREE.BufferGeometry {
    const g = mergeGeometries(this.parts, false);
    for (const p of this.parts) p.dispose();
    this.parts = [];
    return g;
  }
}

const C = {
  stone: 0xd9d2c0,
  stoneDark: 0xa9a292,
  marble: 0xf2efe6,
  wood: 0xa9743f,
  woodDark: 0x7a5230,
  woodLight: 0xc99a5b,
  roofBlue: 0x2f5fb3,
  roofRed: 0xb5452f,
  roofGreen: 0x3f8f4f,
  roofDark: 0x4a4a55,
  gold: 0xf2c744,
  soil: 0x8a6a3c,
  wheat: 0xe8c84a,
  leaf: 0x4fae4a,
  leafDark: 0x3a8f3f,
  metal: 0xb9c0c9,
  dark: 0x2b2b33,
  skin: 0xf1c27d,
  cloth: 0xe9e2d0,
  red: 0xd43a3a,
  enemyStone: 0x5d5866,
  enemyDark: 0x45414d,
  enemyRoof: 0xa32a2a,
  tent: 0xc9a36b,
  fire: 0xff8a2a,
  white: 0xffffff,
  black: 0x1c1c22,
  pad: 0xb8ad92,
  grass: 0xa9c27a,
};

const corners: [number, number][] = [
  [-1, -1],
  [1, -1],
  [-1, 1],
  [1, 1],
];

function tree(g: GB, x: number, y: number, z: number, s = 1): void {
  g.box(0.24 * s, 0.7 * s, 0.24 * s, C.woodDark, x, y, z);
  g.box(1.1 * s, 0.8 * s, 1.1 * s, C.leaf, x, y + 0.6 * s, z);
  g.box(0.75 * s, 0.6 * s, 0.75 * s, 0x62c257, x, y + 1.4 * s, z);
}

function horse(g: GB, x: number, y: number, z: number, color: number): void {
  g.box(0.3, 0.32, 0.8, color, x, y + 0.36, z);
  for (const [dx, dz] of [
    [-0.1, -0.3],
    [0.1, -0.3],
    [-0.1, 0.3],
    [0.1, 0.3],
  ])
    g.box(0.09, 0.36, 0.09, 0x5a3d22, x + dx, y, z + dz);
  g.box(0.2, 0.4, 0.22, color, x, y + 0.56, z + 0.42);
  g.box(0.18, 0.2, 0.34, color, x, y + 0.84, z + 0.56);
  g.box(0.06, 0.16, 0.4, C.dark, x, y + 0.66, z - 0.12);
}

function buildModel(g: GB, type: BuildingType, lvl: number): void {
  switch (type) {
    case 'hall': {
      g.box(3.3, 0.3, 3.3, C.stoneDark);
      g.box(3.0, 1.5, 3.0, C.stone, 0, 0.3, 0);
      g.box(3.08, 0.14, 3.08, lvl >= 3 ? C.gold : C.stoneDark, 0, 1.5, 0);
      g.box(2.2, 1.1, 2.2, C.marble, 0, 1.64, 0);
      g.roof(2.7, 1.1, 2.7, C.roofBlue, 0, 2.74, 0);
      const th = 2.3 + Math.min(lvl, 10) * 0.12;
      for (const [sx, sz] of corners) {
        g.box(0.85, th, 0.85, C.stone, sx * 1.35, 0.3, sz * 1.35);
        g.box(0.97, 0.12, 0.97, C.stoneDark, sx * 1.35, 0.3 + th, sz * 1.35);
        g.roof(1.05, 0.7, 1.05, C.roofBlue, sx * 1.35, 0.42 + th, sz * 1.35);
      }
      g.box(0.8, 1.0, 0.12, C.woodDark, 0, 0.3, 1.52);
      g.box(0.35, 0.4, 0.08, C.dark, -0.9, 1.0, 1.52);
      g.box(0.35, 0.4, 0.08, C.dark, 0.9, 1.0, 1.52);
      g.box(0.08, 1.2, 0.08, C.woodDark, 0, 3.6, 0);
      g.box(0.6, 0.4, 0.05, C.roofBlue, 0.32, 4.35, 0);
      break;
    }
    case 'farm': {
      g.box(3.5, 0.1, 3.5, C.soil);
      for (let i = 0; i < 6; i++) g.box(3.2, 0.22, 0.26, i % 2 ? C.wheat : 0xd9b83a, 0, 0.1, -1.45 + i * 0.58);
      g.box(1.1, 0.9, 1.0, C.roofRed, -1.0, 0.1, -1.1);
      g.roof(1.3, 0.55, 1.2, C.cloth, -1.0, 1.0, -1.1);
      g.box(0.35, 0.5, 0.06, C.woodDark, -1.0, 0.1, -0.58);
      if (lvl >= 2) {
        g.cyl(0.22, 0.32, 1.5, C.cloth, 1.1, 0.1, -1.1, 6);
        g.roof(0.7, 0.45, 0.7, C.roofRed, 1.1, 1.6, -1.1);
        g.box(0.08, 1.4, 0.06, C.woodDark, 1.1, 0.6, -0.78);
        g.box(1.4, 0.08, 0.06, C.woodDark, 1.1, 1.26, -0.78);
      }
      if (lvl >= 4) {
        g.cyl(0.3, 0.3, 1.2, C.metal, -1.1, 0.1, 1.1, 8);
        g.roof(0.7, 0.35, 0.7, C.roofDark, -1.1, 1.3, 1.1);
      }
      break;
    }
    case 'lumber': {
      g.box(3.5, 0.1, 3.5, C.grass);
      g.box(2.0, 1.0, 1.5, C.wood, -0.5, 0.1, -0.8);
      g.roof(2.3, 0.7, 1.8, C.woodDark, -0.5, 1.1, -0.8);
      g.box(0.5, 0.6, 0.06, C.woodDark, -0.5, 0.1, -0.03);
      g.box(1.5, 0.26, 0.26, C.woodLight, 0.7, 0.1, 1.0);
      g.box(1.5, 0.26, 0.26, C.woodLight, 0.7, 0.1, 0.7);
      g.box(1.5, 0.26, 0.26, C.woodLight, 0.7, 0.36, 0.85);
      g.box(0.9, 0.35, 0.6, C.woodDark, -1.1, 0.1, 0.9);
      g.cyl(0.32, 0.32, 0.06, C.metal, -1.1, 0.45, 0.9, 10);
      tree(g, 1.25, 0.1, -1.2, 0.9);
      break;
    }
    case 'quarry': {
      g.box(3.5, 0.12, 3.5, 0xb8b2a6);
      g.box(3.0, 0.45, 3.0, C.stoneDark, 0, 0.12, 0);
      g.box(2.2, 0.5, 2.2, C.stone, -0.3, 0.57, -0.3);
      g.box(1.3, 0.55, 1.3, C.marble, -0.55, 1.07, -0.55);
      g.box(0.14, 1.9, 0.14, C.woodDark, 1.1, 0.12, 1.1);
      g.box(1.2, 0.12, 0.12, C.woodDark, 0.55, 1.9, 1.1);
      g.box(0.05, 0.6, 0.05, C.dark, 0.05, 1.3, 1.1);
      g.box(0.35, 0.3, 0.35, C.marble, 0.05, 1.0, 1.1);
      g.box(0.45, 0.35, 0.45, C.marble, 1.0, 0.12, -1.1);
      g.box(0.45, 0.35, 0.45, C.stone, 0.45, 0.12, -1.25);
      break;
    }
    case 'mine': {
      g.box(3.5, 0.12, 3.5, 0xa89a7a);
      g.box(2.8, 1.3, 2.2, 0x7d7468, 0, 0.12, -0.4);
      g.box(2.0, 0.8, 1.6, 0x8d8478, 0.2, 1.42, -0.5);
      g.box(0.9, 1.0, 0.2, C.black, -0.4, 0.12, 0.72);
      g.box(0.14, 1.1, 0.14, C.woodDark, -0.95, 0.12, 0.78);
      g.box(0.14, 1.1, 0.14, C.woodDark, 0.15, 0.12, 0.78);
      g.box(1.3, 0.14, 0.14, C.woodDark, -0.4, 1.22, 0.78);
      for (const [x, y, z] of [
        [1.2, 0.12, 1.0],
        [0.9, 0.12, 1.3],
        [1.35, 0.12, 0.5],
        [0.6, 1.42, 0.2],
      ])
        g.box(0.28, 0.28, 0.28, C.gold, x, y, z, 0.6);
      g.box(0.6, 0.3, 0.4, C.wood, -1.3, 0.3, 1.2);
      g.box(0.5, 0.12, 0.3, C.gold, -1.3, 0.6, 1.2);
      break;
    }
    case 'barracks': {
      g.box(3.5, 0.12, 3.5, C.pad);
      g.box(3.0, 1.2, 2.0, C.stone, 0, 0.12, -0.5);
      g.roof(3.3, 0.9, 2.3, C.roofRed, 0, 1.32, -0.5);
      g.box(0.6, 0.85, 0.08, C.woodDark, 0, 0.12, 0.52);
      g.box(0.5, 0.5, 0.08, C.roofBlue, -1.0, 0.6, 0.52);
      g.box(0.5, 0.5, 0.08, C.roofBlue, 1.0, 0.6, 0.52);
      g.box(1.2, 0.08, 0.08, C.woodDark, 0.9, 0.6, 1.3);
      g.box(0.08, 0.7, 0.08, C.woodDark, 0.35, 0.12, 1.3);
      g.box(0.08, 0.7, 0.08, C.woodDark, 1.45, 0.12, 1.3);
      for (const x of [0.6, 0.9, 1.2]) g.box(0.06, 0.9, 0.06, C.metal, x, 0.12, 1.3);
      g.box(0.1, 0.7, 0.1, C.woodDark, -1.1, 0.12, 1.2);
      g.box(0.5, 0.14, 0.14, C.wood, -1.1, 0.62, 1.2);
      g.box(0.26, 0.26, 0.26, C.wheat, -1.1, 0.82, 1.2);
      if (lvl >= 2) {
        g.box(0.08, 1.0, 0.08, C.woodDark, 1.3, 1.3, -0.5);
        g.box(0.5, 0.35, 0.05, C.roofBlue, 1.58, 1.95, -0.5);
      }
      break;
    }
    case 'archery': {
      g.box(3.5, 0.12, 3.5, C.grass);
      for (const [x, z] of [
        [-1.3, -1.3],
        [1.3, -1.3],
        [-1.3, 0.3],
        [1.3, 0.3],
      ])
        g.box(0.2, 1.3, 0.2, C.wood, x, 0.12, z);
      g.roof(3.1, 0.7, 2.1, C.roofGreen, 0, 1.42, -0.5);
      g.box(2.6, 0.08, 1.6, C.woodLight, 0, 0.12, -0.5);
      for (const x of [-1.0, 0, 1.0]) {
        g.box(0.08, 0.4, 0.08, C.woodDark, x, 0.12, 1.3);
        g.box(0.5, 0.5, 0.08, C.white, x, 0.4, 1.3);
        g.box(0.3, 0.3, 0.1, C.red, x, 0.5, 1.3);
        g.box(0.12, 0.12, 0.12, C.gold, x, 0.59, 1.3);
      }
      break;
    }
    case 'stable': {
      g.box(3.5, 0.12, 3.5, C.grass);
      g.box(2.8, 1.2, 1.8, C.wood, 0, 0.12, -0.7);
      g.roof(3.1, 0.8, 2.1, C.woodDark, 0, 1.32, -0.7);
      g.box(0.7, 0.8, 0.08, C.black, -0.8, 0.12, 0.22);
      g.box(0.7, 0.8, 0.08, C.black, 0.8, 0.12, 0.22);
      for (let i = 0; i < 5; i++) g.box(0.1, 0.5, 0.1, C.woodLight, -1.5 + i * 0.75, 0.12, 1.5);
      g.box(3.1, 0.07, 0.07, C.woodLight, 0, 0.42, 1.5);
      g.box(0.07, 0.07, 1.0, C.woodLight, -1.5, 0.42, 1.0);
      g.box(0.07, 0.07, 1.0, C.woodLight, 1.5, 0.42, 1.0);
      horse(g, 0, 0.12, 0.9, 0x8a5a34);
      break;
    }
    case 'siege': {
      g.box(3.5, 0.12, 3.5, C.pad);
      g.box(2.6, 1.3, 2.0, C.stoneDark, 0, 0.12, -0.6);
      g.roof(2.9, 0.7, 2.3, C.roofDark, 0, 1.42, -0.6);
      g.box(0.9, 0.9, 0.08, C.black, 0, 0.12, 0.42);
      g.box(0.9, 0.16, 1.3, C.wood, 0.7, 0.34, 1.0);
      for (const [x, z] of [
        [0.25, 0.55],
        [1.15, 0.55],
        [0.25, 1.45],
        [1.15, 1.45],
      ])
        g.box(0.14, 0.36, 0.36, C.woodDark, x, 0.12, z);
      g.box(0.1, 0.9, 0.1, C.woodDark, 0.4, 0.5, 1.0);
      g.box(0.1, 0.9, 0.1, C.woodDark, 1.0, 0.5, 1.0);
      g.box(0.12, 0.12, 1.5, C.woodLight, 0.7, 1.1, 0.85, 0, 0.5);
      g.box(0.34, 0.22, 0.34, C.stoneDark, 0.7, 1.35, 0.25);
      break;
    }
    case 'academy': {
      g.box(3.5, 0.12, 3.5, C.pad);
      g.box(2.8, 0.25, 2.8, C.marble, 0, 0.12, 0);
      g.box(2.4, 1.3, 2.4, C.cloth, 0, 0.37, 0);
      for (const x of [-1.1, -0.37, 0.37, 1.1]) g.cyl(0.14, 0.14, 1.3, C.marble, x, 0.37, 1.45, 6);
      g.box(2.8, 0.2, 2.8, C.marble, 0, 1.67, 0);
      g.roof(2.3, 0.9, 2.3, C.roofBlue, 0, 1.87, 0);
      g.box(0.08, 0.5, 0.08, C.gold, 0, 2.7, 0);
      break;
    }
    case 'hospital': {
      g.box(3.5, 0.12, 3.5, C.pad);
      g.box(2.6, 1.3, 2.2, C.white, 0, 0.12, -0.3);
      g.roof(2.9, 0.7, 2.5, 0xe57373, 0, 1.42, -0.3);
      g.box(0.6, 0.85, 0.08, C.woodLight, 0, 0.12, 0.82);
      g.box(0.9, 0.26, 0.06, 0x4caf50, 0, 0.75, 0.84);
      g.box(0.26, 0.9, 0.06, 0x4caf50, 0, 0.43, 0.84);
      break;
    }
    case 'wall':
    case 'tower':
      g.box(2.2, 1.6, 2.2, C.stone, 0, 0, 0);
      g.roof(2.6, 0.9, 2.6, C.roofBlue, 0, 1.6, 0);
      break;
  }
}

const cache = new Map<string, THREE.BufferGeometry>();

function cached(key: string, make: () => THREE.BufferGeometry): THREE.BufferGeometry {
  let g = cache.get(key);
  if (!g) {
    g = make();
    cache.set(key, g);
  }
  return g;
}

export function buildingGeo(type: BuildingType, level: number): THREE.BufferGeometry {
  const lvl = Math.max(1, level);
  return cached(`b:${type}:${lvl}`, () => {
    const g = new GB();
    buildModel(g, type, lvl);
    const geo = g.build();
    geo.scale(1, 1 + Math.min(lvl, 15) * 0.03, 1);
    return geo;
  });
}

/** Стройплощадка (здание ещё не достроено). */
export function siteGeo(): THREE.BufferGeometry {
  return cached('site', () => {
    const g = new GB();
    g.box(3.4, 0.12, 3.4, C.soil);
    for (const [sx, sz] of corners) g.box(0.14, 1.7, 0.14, C.woodLight, sx * 1.4, 0.12, sz * 1.4);
    for (const s of [-1, 1]) {
      g.box(2.9, 0.1, 0.1, C.woodLight, 0, 1.7, s * 1.4);
      g.box(0.1, 0.1, 2.9, C.woodLight, s * 1.4, 1.7, 0);
    }
    g.box(1.7, 0.8, 1.7, C.stone, 0, 0.12, 0);
    g.box(0.5, 0.3, 0.5, C.woodLight, 1.0, 0.12, 1.0);
    return g.build();
  });
}

/** Стены города с воротами и угловыми башнями. */
export function cityWallGeo(wallLvl: number, towerLvl: number): THREE.BufferGeometry {
  return cached(`w:${wallLvl}:${towerLvl}`, () => {
    const g = new GB();
    const H = CITY_HALF;
    const lvl = Math.max(1, wallLvl);
    const col = lvl <= 2 ? C.wood : lvl <= 5 ? C.stone : C.marble;
    const colDark = lvl <= 2 ? C.woodDark : lvl <= 5 ? C.stoneDark : 0xcfc8b8;
    const h = 1.2 + Math.min(lvl, 12) * 0.12;
    const th = 0.9;
    const put = (w: number, hh: number, d: number, color: number, x: number, y: number, z: number, ry: number): void => {
      const c = Math.cos(ry);
      const s = Math.sin(ry);
      g.box(w, hh, d, color, x * c + z * s, y, -x * s + z * c, ry);
    };
    if (wallLvl > 0) {
      for (let side = 0; side < 4; side++) {
        const ry = (side * Math.PI) / 2;
        for (const dir of [-1, 1]) {
          put(7.8, h, th, col, dir * 6.95, 0, H, ry);
          for (let i = 0; i < 4; i++) put(0.9, 0.4, th + 0.1, colDark, dir * 6.95 - 3.0 + i * 2.0, h, H, ry);
        }
        put(0.9, h + 0.7, th + 0.3, colDark, -2.6, 0, H, ry);
        put(0.9, h + 0.7, th + 0.3, colDark, 2.6, 0, H, ry);
        put(6.1, 0.5, th + 0.2, col, 0, h + 0.2, H, ry);
      }
    }
    for (const [sx, sz] of corners) {
      const base = wallLvl > 0 ? h : 0.8;
      const t = towerLvl > 0 ? 2.2 + Math.min(towerLvl, 12) * 0.22 : 1.2;
      g.box(2.3, base + t, 2.3, col, sx * H, 0, sz * H);
      g.box(2.6, 0.25, 2.6, colDark, sx * H, base + t, sz * H);
      if (towerLvl > 0) g.roof(2.9, 1.3, 2.9, C.roofBlue, sx * H, base + t + 0.25, sz * H);
    }
    return g.build();
  });
}

export function fortressGeo(level: number): THREE.BufferGeometry {
  return cached(`f:${level}`, () => {
    const g = new GB();
    const s = C.enemyStone;
    const d = C.enemyDark;
    const r = C.enemyRoof;
    g.box(4.2, 2.6, 4.2, s);
    g.box(4.4, 0.2, 4.4, d, 0, 2.6, 0);
    g.box(3.0, 1.8, 3.0, s, 0, 2.8, 0);
    g.roof(3.6, 1.4, 3.6, r, 0, 4.6, 0);
    for (const [sx, sz] of corners) {
      g.box(1.0, 4.2, 1.0, d, sx * 1.7, 0, sz * 1.7);
      g.roof(1.3, 0.9, 1.3, r, sx * 1.7, 4.2, sz * 1.7);
      g.box(1.7, 3.0, 1.7, s, sx * 4.6, 0, sz * 4.6);
      g.box(1.9, 0.2, 1.9, d, sx * 4.6, 3.0, sz * 4.6);
      g.roof(2.1, 1.0, 2.1, r, sx * 4.6, 3.2, sz * 4.6);
    }
    for (let side = 0; side < 4; side++) {
      const ry = (side * Math.PI) / 2;
      const c = Math.cos(ry);
      const sn = Math.sin(ry);
      const put = (w: number, hh: number, dd: number, color: number, x: number, z: number): void => {
        g.box(w, hh, dd, color, x * c + z * sn, 0, -x * sn + z * c, ry);
      };
      for (const dir of [-1, 1]) put(2.9, 1.6, 0.8, s, dir * 2.85, 4.6);
      put(2.4, 2.0, 1.0, d, 0, 4.6);
      put(1.2, 1.3, 1.1, C.black, 0, 4.6);
    }
    g.box(0.08, 1.2, 0.08, d, 0, 6.0, 0);
    g.box(0.7, 0.45, 0.05, r, 0.38, 6.75, 0);
    const geo = g.build();
    geo.scale(1, 1 + Math.min(level, 15) * 0.03, 1);
    return geo;
  });
}

export function campGeo(level: number): THREE.BufferGeometry {
  return cached(`c:${level}`, () => {
    const g = new GB();
    const n = Math.min(2 + level, 7);
    for (let i = 0; i < n; i++) {
      const a = (i / n) * Math.PI * 2 + 0.4;
      const x = Math.cos(a) * 1.95;
      const z = Math.sin(a) * 1.95;
      g.box(1.05, 0.5, 1.05, C.tent, x, 0, z, -a);
      g.roof(1.2, 0.8, 1.2, i % 2 ? 0x8f3a2e : C.tent, x, 0.5, z);
    }
    g.box(1.4, 0.8, 1.4, 0x8f3a2e);
    g.roof(1.75, 1.1, 1.75, 0x6e2a22, 0, 0.8, 0);
    g.box(0.07, 2.3, 0.07, C.woodDark, 0, 0, 0);
    g.box(0.7, 0.45, 0.05, C.black, 0.38, 1.85, 0);
    g.box(0.5, 0.12, 0.5, C.woodDark, 0, 0, 2.75);
    g.box(0.28, 0.3, 0.28, C.fire, 0, 0.12, 2.75, 0.78);
    return g.build();
  });
}

export function campWallGeo(): THREE.BufferGeometry {
  return cached('cw', () => {
    const g = new GB();
    for (let i = 0; i < 24; i++) {
      const a = (i / 24) * Math.PI * 2;
      const w = Math.atan2(Math.sin(a), Math.cos(a));
      if (Math.abs(w) < 0.3) continue;
      g.box(0.26, 0.95 + (i % 3) * 0.12, 0.26, C.wood, Math.cos(a) * 3.4, 0, Math.sin(a) * 3.4, -a);
    }
    return g.build();
  });
}

export function nodeGeo(type: ResType): THREE.BufferGeometry {
  return cached(`n:${type}`, () => {
    const g = new GB();
    if (type === 'food') {
      g.box(3.0, 0.1, 3.0, C.soil);
      for (let i = 0; i < 5; i++) g.box(2.7, 0.24, 0.3, i % 2 ? C.wheat : 0xd9b83a, 0, 0.1, -1.15 + i * 0.58);
      g.box(0.8, 0.7, 0.8, C.woodLight, 1.0, 0.1, 1.0);
      g.roof(1.0, 0.45, 1.0, C.roofRed, 1.0, 0.8, 1.0);
    } else if (type === 'wood') {
      tree(g, -0.8, 0, -0.7, 1.2);
      tree(g, 0.8, 0, -0.4, 1.0);
      tree(g, 0, 0, 0.6, 0.85);
      g.box(1.4, 0.26, 0.26, C.woodLight, -0.6, 0, 1.3);
      g.box(1.4, 0.26, 0.26, C.woodLight, -0.6, 0.26, 1.3);
    } else if (type === 'stone') {
      g.box(2.6, 0.12, 2.6, 0xb8b2a6);
      g.box(1.4, 0.9, 1.2, C.stoneDark, -0.4, 0.12, -0.3, 0.3);
      g.box(1.0, 0.7, 0.9, C.stone, 0.7, 0.12, 0.4, -0.4);
      g.box(0.7, 0.5, 0.7, C.marble, 0.6, 0.12, -0.8, 0.5);
      g.box(0.5, 0.4, 0.5, C.stone, -0.9, 0.12, 0.8);
    } else {
      g.box(2.6, 0.12, 2.6, 0x8a7f70);
      g.box(1.6, 1.0, 1.4, 0x6b6258, -0.3, 0.12, -0.3, 0.2);
      g.box(1.0, 0.6, 0.9, 0x7d7468, -0.5, 1.12, -0.4, 0.5);
      for (const [x, y, z] of [
        [0.8, 0.12, 0.7],
        [0.5, 0.12, 1.0],
        [1.0, 0.12, 0.2],
        [-0.2, 1.12, -0.1],
        [-1.0, 0.12, 0.8],
      ])
        g.box(0.3, 0.3, 0.3, C.gold, x, y, z, 0.6);
    }
    return g.build();
  });
}

export function treeGeo(variant: number): THREE.BufferGeometry {
  return cached(`t:${variant}`, () => {
    const g = new GB();
    if (variant === 0) {
      g.box(0.3, 0.9, 0.3, C.woodDark);
      g.box(1.3, 0.9, 1.3, C.leaf, 0, 0.8, 0);
      g.box(0.9, 0.7, 0.9, 0x62c257, 0, 1.7, 0);
    } else {
      g.box(0.26, 0.8, 0.26, C.woodDark);
      g.roof(1.5, 1.1, 1.5, C.leafDark, 0, 0.6, 0);
      g.roof(1.1, 1.0, 1.1, 0x2f7d3a, 0, 1.3, 0);
      g.roof(0.7, 0.8, 0.7, C.leafDark, 0, 2.0, 0);
    }
    return g.build();
  });
}

export type Team = 'player' | 'barb' | 'enemy';
export const TEAM: Record<Team, { main: number; dark: number; trim: number }> = {
  player: { main: 0x2f6fed, dark: 0x1d4fb0, trim: 0xffd24a },
  barb: { main: 0x9c6b3a, dark: 0x6e4a26, trim: 0xd94a2a },
  enemy: { main: 0xd43a3a, dark: 0x9a2222, trim: 0x2b2b33 },
};

function man(g: GB, x: number, y: number, z: number, T: { main: number; dark: number; trim: number }, kind: 'inf' | 'arc'): void {
  g.box(0.16, 0.3, 0.18, T.dark, x - 0.1, y, z);
  g.box(0.16, 0.3, 0.18, T.dark, x + 0.1, y, z);
  g.box(0.42, 0.34, 0.24, T.main, x, y + 0.3, z);
  g.box(0.12, 0.32, 0.14, T.main, x - 0.28, y + 0.32, z);
  g.box(0.12, 0.32, 0.14, T.main, x + 0.28, y + 0.32, z);
  g.box(0.26, 0.26, 0.26, C.skin, x, y + 0.66, z);
  if (kind === 'inf') {
    g.box(0.32, 0.12, 0.32, C.metal, x, y + 0.9, z);
    g.box(0.06, 0.5, 0.06, C.metal, x + 0.34, y + 0.45, z + 0.1);
    g.box(0.08, 0.34, 0.34, T.trim, x - 0.36, y + 0.34, z + 0.05);
  } else {
    g.box(0.3, 0.1, 0.3, T.dark, x, y + 0.9, z);
    g.box(0.05, 0.55, 0.05, C.woodDark, x + 0.33, y + 0.36, z + 0.14);
    g.box(0.1, 0.3, 0.1, C.woodDark, x - 0.12, y + 0.42, z - 0.18);
  }
}

/** Боец: пехотинец, лучник, всадник или катапульта. Смотрит в +Z. */
export function unitGeo(type: TroopType, team: Team): THREE.BufferGeometry {
  return cached(`u:${type}:${team}`, () => {
    const g = new GB();
    const T = TEAM[team];
    if (type === 'inf') man(g, 0, 0, 0, T, 'inf');
    else if (type === 'arc') man(g, 0, 0, 0, T, 'arc');
    else if (type === 'cav') {
      horse(g, 0, 0, 0, team === 'barb' ? 0x6b4a2e : 0x8a5a34);
      g.box(0.36, 0.34, 0.22, T.main, 0, 0.68, -0.05);
      g.box(0.26, 0.26, 0.26, C.skin, 0, 1.02, -0.05);
      g.box(0.32, 0.12, 0.32, C.metal, 0, 1.26, -0.05);
      g.box(0.05, 0.05, 1.3, C.woodLight, 0.26, 0.82, 0.25);
      g.box(0.08, 0.3, 0.3, T.trim, -0.26, 0.7, 0);
    } else {
      g.box(0.7, 0.14, 1.1, C.wood, 0, 0.26, 0);
      for (const [dx, dz] of [
        [-0.38, -0.38],
        [0.38, -0.38],
        [-0.38, 0.38],
        [0.38, 0.38],
      ])
        g.box(0.1, 0.34, 0.34, C.woodDark, dx, 0, dz);
      g.box(0.09, 0.8, 0.09, C.woodDark, -0.26, 0.4, 0);
      g.box(0.09, 0.8, 0.09, C.woodDark, 0.26, 0.4, 0);
      g.box(0.1, 0.1, 1.3, C.woodLight, 0, 0.95, -0.05, 0, 0.5);
      g.box(0.3, 0.2, 0.3, C.stoneDark, 0, 1.15, -0.6);
      g.box(0.3, 0.16, 0.3, T.main, 0, 0.4, 0.5);
    }
    return g.build();
  });
}

/** Командир — для портретов и знамени. */
export function heroGeo(color: number, spec: TroopType | 'all'): THREE.BufferGeometry {
  return cached(`h:${color}:${spec}`, () => {
    const g = new GB();
    g.box(0.2, 0.36, 0.22, C.dark, -0.12, 0, 0);
    g.box(0.2, 0.36, 0.22, C.dark, 0.12, 0, 0);
    g.box(0.52, 0.42, 0.3, color, 0, 0.36, 0);
    g.box(0.14, 0.38, 0.16, color, -0.34, 0.38, 0);
    g.box(0.14, 0.38, 0.16, color, 0.34, 0.38, 0);
    g.box(0.6, 0.95, 0.06, C.gold, 0, 0.08, -0.2);
    g.box(0.34, 0.34, 0.34, C.skin, 0, 0.8, 0);
    g.box(0.4, 0.12, 0.4, color, 0, 1.12, 0);
    g.box(0.1, 0.22, 0.1, C.gold, 0, 1.24, 0);
    if (spec === 'arc') {
      g.box(0.06, 0.8, 0.06, C.woodDark, 0.42, 0.3, 0.16);
      g.box(0.1, 0.4, 0.1, C.woodDark, -0.16, 0.5, -0.26);
    } else if (spec === 'siege') {
      g.box(0.08, 0.9, 0.08, C.woodDark, 0.42, 0.3, 0.12);
      g.box(0.34, 0.26, 0.26, C.metal, 0.42, 1.1, 0.12);
    } else if (spec === 'cav') {
      g.box(0.06, 0.06, 1.5, C.woodLight, 0.42, 0.62, 0.3);
      g.box(0.08, 0.4, 0.4, C.gold, -0.44, 0.36, 0.05);
    } else {
      g.box(0.08, 0.8, 0.08, C.metal, 0.42, 0.42, 0.14);
      g.box(0.24, 0.06, 0.08, C.gold, 0.42, 1.16, 0.14);
      if (spec === 'all') {
        g.box(0.08, 0.08, 0.08, C.gold, -0.14, 1.24, 0.14);
        g.box(0.08, 0.08, 0.08, C.gold, 0.14, 1.24, 0.14);
      }
    }
    return g.build();
  });
}

export function bannerGeo(color: number): THREE.BufferGeometry {
  return cached(`bn:${color}`, () => {
    const g = new GB();
    g.box(0.07, 2.0, 0.07, C.woodDark);
    g.box(0.7, 0.45, 0.05, color, 0.38, 1.5, 0);
    g.box(0.08, 0.08, 0.08, C.gold, 0, 2.0, 0);
    return g.build();
  });
}
