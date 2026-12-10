// Catppuccin Mocha now-playing card, top-right. Hidden when Spotify is not running.
import { run } from 'uebersicht';

export const refreshFrequency = 2000;

const SCRIPT = `
if application "Spotify" is not running then return "OFF"
tell application "Spotify"
  if player state is stopped then return "OFF"
  set t to current track
  return (player state as string) & "||" & (name of t) & "||" & (artist of t) & "||" & (artwork url of t) & "||" & (player position as string) & "||" & ((duration of t) as string)
end tell`;

export const command = `osascript <<'EOS'\n${SCRIPT}\nEOS`;

const ctl = (c) => run(`osascript -e 'if application "Spotify" is running then tell application "Spotify" to ${c}'`);

export const className = `
  top: 64px;
  right: 32px;
  width: 340px;
  box-sizing: border-box;
  color: #cdd6f4;
  font-family: "MesloLGS Nerd Font Mono", monospace;
  .card {
    display: flex; gap: 14px; padding: 14px;
    background: rgba(30, 30, 46, 0.72);
    backdrop-filter: blur(24px) saturate(140%);
    -webkit-backdrop-filter: blur(24px) saturate(140%);
    border: 1px solid rgba(203, 166, 247, 0.28);
    border-radius: 12px;
  }
  .card.hidden { display: none; }
  .art { width: 88px; height: 88px; border-radius: 8px; background: #313244 center/cover; flex: none; }
  .meta { flex: 1; min-width: 0; display: flex; flex-direction: column; justify-content: space-between; }
  .title { font-size: 14px; font-weight: 700; color: #cdd6f4; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
  .artist { font-size: 12px; color: #a6adc8; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
  .bar { height: 4px; border-radius: 2px; background: rgba(166, 173, 200, 0.2); overflow: hidden; }
  .fill { height: 100%; background: linear-gradient(90deg, #cba6f7, #89b4fa); }
  .btns { display: flex; justify-content: center; gap: 18px; }
  .btn { cursor: pointer; font-size: 18px; color: #a6adc8; user-select: none; }
  .btn:hover { color: #cba6f7; }
  .btn.play { color: #a6e3a1; }
`;

export const render = ({ output }) => {
  const out = (output || '').trim();
  if (!out || out === 'OFF') return <div className="card hidden" />;
  const [state, name, artist, art, pos, dur] = out.split('||');
  const pct = Math.min(100, Math.max(0, (parseFloat(pos) / (parseFloat(dur) / 1000 || 1)) * 100)) || 0;
  const playing = state === 'playing';
  return (
    <div className="card">
      <div className="art" style={{ backgroundImage: art ? `url(${art})` : 'none' }} />
      <div className="meta">
        <div>
          <div className="title">{name}</div>
          <div className="artist">{artist}</div>
        </div>
        <div className="bar"><div className="fill" style={{ width: `${pct}%` }} /></div>
        <div className="btns">
          <span className="btn" onClick={() => ctl('previous track')}>󰒮</span>
          <span className="btn play" onClick={() => ctl('playpause')}>{playing ? '󰏤' : '󰐊'}</span>
          <span className="btn" onClick={() => ctl('next track')}>󰒭</span>
        </div>
      </div>
    </div>
  );
};
