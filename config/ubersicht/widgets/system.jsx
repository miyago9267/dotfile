// Catppuccin Mocha system stats, bottom-left. Refreshes every 5s.
export const refreshFrequency = 5000;

export const command = `
cpu=$(ps -A -o %cpu= | awk -v n=$(sysctl -n hw.ncpu) '{s+=$1} END {v=s/n; if(v>100)v=100; printf "%.0f", v}')
mem=$(memory_pressure | awk '/free percentage/ {gsub("%","",$5); printf "%d", 100-$5}')
bat=$(pmset -g batt | awk -F'[;\\t]' 'NR==2 {split($2,a,"%"); gsub(/ /,"",a[1]); print a[1]}')
chg=$(pmset -g batt | grep -q "AC Power" && echo 1 || echo 0)
echo "$cpu|$mem|$bat|$chg"`;

export const className = `
  bottom: 32px;
  left: 32px;
  width: 260px;
  padding: 16px 20px;
  box-sizing: border-box;
  color: #cdd6f4;
  font-family: "MesloLGS Nerd Font Mono", monospace;
  background: rgba(30, 30, 46, 0.72);
  backdrop-filter: blur(24px) saturate(140%);
  -webkit-backdrop-filter: blur(24px) saturate(140%);
  border: 1px solid rgba(203, 166, 247, 0.28);
  border-radius: 12px;
  .row { margin-bottom: 12px; }
  .row:last-child { margin-bottom: 0; }
  .head { display: flex; justify-content: space-between; font-size: 13px; margin-bottom: 5px; }
  .lbl { color: #a6adc8; }
  .track { height: 6px; border-radius: 3px; background: rgba(166, 173, 200, 0.2); overflow: hidden; }
  .fill { height: 100%; border-radius: 3px; }
`;

const Row = ({ label, pct, color }) => (
  <div className="row">
    <div className="head"><span className="lbl">{label}</span><span style={{ color }}>{pct}%</span></div>
    <div className="track"><div className="fill" style={{ width: `${pct}%`, background: color }} /></div>
  </div>
);

export const render = ({ output }) => {
  const [cpu, mem, bat, chg] = (output || '0|0|0|0').trim().split('|').map((v) => parseInt(v, 10) || 0);
  return (
    <div>
      <Row label="󰻠 CPU" pct={cpu} color="#89b4fa" />
      <Row label="󰍛 MEM" pct={mem} color="#cba6f7" />
      <Row label={chg ? '󰂄 BAT' : '󰁹 BAT'} pct={bat} color={bat <= 20 && !chg ? '#fab387' : '#a6e3a1'} />
    </div>
  );
};
