// Эксперимент: сколько войск нужно, чтобы взять цитадель (Ратуша уже улучшена до L+1).
// GFRAC — гарнизон как доля от максимальной армии игрока.
import { Sim, total } from '../src/game/sim';
const G = Number(process.env.GFRAC || 0.5);
const levels = (process.env.LEVELS || '1,3,5,8,12').split(',').map(Number);
for (const L of levels) {
  const base = new Sim(L, 'normal', 5);
  base.hall().level = L + 1;
  const fort = base.fort()!;
  const slots = base.slots();
  const cap = base.marchCap(base.commanders[0]);
  const army = slots * cap;
  const scale = (G * army) / total(fort.troops);
  for (const k of Object.keys(fort.troops) as (keyof typeof fort.troops)[]) fort.troops[k] = Math.round(fort.troops[k] * scale);
  const out: string[] = [];
  for (const comp of ['nosiege', 'siege'] as const) {
    if (comp === 'siege' && L < 4) continue;
    let need = -1;
    let losses = 0;
    for (let k = 0.3; k <= 1.201; k += 0.05) {
      const s = new Sim(L, 'normal', 5);
      s.hall().level = L + 1;
      const f = s.fort()!;
      for (const t of Object.keys(f.troops) as (keyof typeof f.troops)[]) f.troops[t] = fort.troops[t];
      const per = Math.round(cap * k);
      const sh = comp === 'siege' ? [0.35, 0.25, 0.2, 0.2] : [0.45, 0.3, 0.25, 0];
      for (const c of s.commanders) {
        const tr = { inf: Math.round(per * sh[0]), arc: Math.round(per * sh[1]), cav: Math.round(per * sh[2]), siege: Math.round(per * sh[3]) };
        s.reserve = { ...tr };
        s.sendMarch(c.id, tr, { kind: 'fortress', id: f.id });
      }
      for (let i = 0; i < 500 && s.phase === 'playing'; i++) { s.update(0.25); s.events.length = 0; }
      if (s.phase === 'won') { need = k; losses = s.stats.dead / (k * army); break; }
    }
    out.push(`${comp}: need ${need.toFixed(2)}x cap, R=${(need / G).toFixed(2)}, losses ${(losses * 100).toFixed(0)}%`);
  }
  console.log(`L${L} slots ${slots} cap ${cap} fort ${total(fort.troops)} wall ${fort.wallMax} tower ${Math.round(fort.tower)} | ${out.join(' | ')}`);
}
