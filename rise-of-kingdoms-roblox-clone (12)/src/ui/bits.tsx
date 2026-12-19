import { useSyncExternalStore } from 'react';
import { RES_ICON, RES_TYPES, TROOP, TROOP_TYPES, fmt } from '../game/data';
import { game } from '../game/game';
import { total } from '../game/sim';
import type { March, Res, Troops } from '../game/types';

/** Подписка на изменения состояния игры (ресурсы, таймеры, панели). */
export function useGame() {
  useSyncExternalStore(game.subscribe, () => game.version);
  return game;
}

export function Thumb({ k, size = 44 }: { k: string; size?: number }) {
  const src = game.world?.thumbs[k];
  return (
    <span className="thumb" style={{ width: size, height: size }}>
      {src ? <img src={src} alt="" draggable={false} /> : null}
    </span>
  );
}

export function Cost({ cost }: { cost: Partial<Res> }) {
  const sim = game.sim;
  return (
    <span className="cost">
      {RES_TYPES.filter((r) => (cost[r] ?? 0) > 0).map((r) => {
        const lack = sim ? sim.res[r] < (cost[r] ?? 0) : false;
        return (
          <span key={r} className={`chip${lack ? ' lack' : ''}`}>
            <i>{RES_ICON[r]}</i>
            {fmt(cost[r] ?? 0)}
          </span>
        );
      })}
    </span>
  );
}

export function TroopList({ troops }: { troops: Troops }) {
  return (
    <div className="troops">
      {TROOP_TYPES.filter((t) => troops[t] > 0).map((t) => (
        <span key={t} className="tr" title={TROOP[t].name}>
          <Thumb k={`t:${t}`} size={30} />
          {fmt(troops[t])}
        </span>
      ))}
      {total(troops) <= 0 && <span className="tr">нет войск</span>}
    </div>
  );
}

export function marchState(m: March): string {
  switch (m.state) {
    case 'out':
      return 'В пути';
    case 'wait':
      return 'Ждёт союзников';
    case 'gather':
      return 'Сбор ресурсов';
    case 'fight':
      return 'В бою';
    default:
      return 'Возвращается';
  }
}
