// Прогон ботов по уровням: проверка, что каждый уровень проходим и что сложность растёт.
// Запуск: npx tsx scripts/balance.ts
import { runBot } from '../src/game/bot';
import type { Diff } from '../src/game/types';

const diff = (process.argv[2] as Diff) || 'normal';
const from = Number(process.argv[3] || 1);
const to = Number(process.argv[4] || 12);

for (let L = from; L <= to; L++) {
  const rows = [11, 22, 33].map((seed) => runBot(L, diff, seed, 2400));
  const line = rows
    .map((r) => `${r.won ? 'WIN ' : 'FAIL'} ${r.time.toFixed(0).padStart(4)}s (par ${r.par}) dead ${String(r.dead).padStart(5)} camps ${r.camps} raids ${r.raids} attacks ${r.attacks} fortAssaults ${r.assaults}`)
    .join(' | ');
  console.log(`L${String(L).padStart(2)} ${line}`);
}
