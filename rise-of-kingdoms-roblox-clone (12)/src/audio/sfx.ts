// Синтезированные звуковые эффекты (WebAudio) — без внешних файлов.
import type { SfxName } from '../game/types';

class Sfx {
  muted = false;
  private ctx: AudioContext | null = null;
  private last: Record<string, number> = {};

  private ensure(): AudioContext | null {
    if (this.muted) return null;
    if (!this.ctx) {
      const AC = window.AudioContext || (window as unknown as { webkitAudioContext?: typeof AudioContext }).webkitAudioContext;
      if (!AC) return null;
      try {
        this.ctx = new AC();
      } catch {
        return null;
      }
    }
    if (this.ctx.state === 'suspended') void this.ctx.resume();
    return this.ctx;
  }

  private tone(freq: number, dur: number, type: OscillatorType, vol: number, delay = 0, slide = 0): void {
    const ctx = this.ensure();
    if (!ctx) return;
    const t0 = ctx.currentTime + delay;
    const o = ctx.createOscillator();
    const g = ctx.createGain();
    o.type = type;
    o.frequency.setValueAtTime(freq, t0);
    if (slide) o.frequency.exponentialRampToValueAtTime(Math.max(30, freq + slide), t0 + dur);
    g.gain.setValueAtTime(0.0001, t0);
    g.gain.exponentialRampToValueAtTime(vol, t0 + 0.01);
    g.gain.exponentialRampToValueAtTime(0.0001, t0 + dur);
    o.connect(g);
    g.connect(ctx.destination);
    o.start(t0);
    o.stop(t0 + dur + 0.02);
  }

  private noise(dur: number, vol: number, delay = 0, freq = 800): void {
    const ctx = this.ensure();
    if (!ctx) return;
    const n = Math.floor(ctx.sampleRate * dur);
    const buf = ctx.createBuffer(1, n, ctx.sampleRate);
    const d = buf.getChannelData(0);
    for (let i = 0; i < n; i++) d[i] = (Math.random() * 2 - 1) * (1 - i / n);
    const src = ctx.createBufferSource();
    src.buffer = buf;
    const f = ctx.createBiquadFilter();
    f.type = 'lowpass';
    f.frequency.value = freq;
    const g = ctx.createGain();
    g.gain.value = vol;
    src.connect(f);
    f.connect(g);
    g.connect(ctx.destination);
    src.start(ctx.currentTime + delay);
  }

  play(name: SfxName): void {
    const now = performance.now();
    if (now - (this.last[name] ?? 0) < 60) return;
    this.last[name] = now;
    switch (name) {
      case 'click':
        this.tone(660, 0.06, 'triangle', 0.12);
        break;
      case 'build':
        this.tone(180, 0.12, 'square', 0.08);
        this.noise(0.1, 0.12, 0, 600);
        break;
      case 'done':
        this.tone(523, 0.12, 'triangle', 0.14);
        this.tone(784, 0.2, 'triangle', 0.14, 0.1);
        break;
      case 'train':
        this.tone(330, 0.07, 'square', 0.06);
        this.tone(392, 0.07, 'square', 0.06, 0.06);
        break;
      case 'march':
        this.tone(196, 0.18, 'sawtooth', 0.08);
        this.tone(262, 0.25, 'sawtooth', 0.08, 0.14);
        break;
      case 'hit':
        this.noise(0.08, 0.09, 0, 1200);
        break;
      case 'boom':
        this.noise(0.5, 0.3, 0, 300);
        this.tone(70, 0.4, 'sine', 0.25, 0, -30);
        break;
      case 'coin':
        this.tone(988, 0.08, 'triangle', 0.1);
        this.tone(1319, 0.14, 'triangle', 0.1, 0.07);
        break;
      case 'horn':
        this.tone(147, 0.5, 'sawtooth', 0.1);
        this.tone(220, 0.7, 'sawtooth', 0.1, 0.45);
        break;
      case 'win':
        [523, 659, 784, 1047].forEach((f, i) => this.tone(f, 0.3, 'triangle', 0.16, i * 0.14));
        break;
      case 'lose':
        [392, 330, 262, 196].forEach((f, i) => this.tone(f, 0.35, 'sawtooth', 0.1, i * 0.2));
        break;
      case 'skill':
        this.tone(440, 0.25, 'sine', 0.12, 0, 400);
        break;
      case 'error':
        this.tone(160, 0.14, 'square', 0.08);
        break;
    }
  }
}

export const sfx = new Sfx();
