// Catppuccin Mocha clock, top-left
export const refreshFrequency = 1000;

export const command = `date '+%H:%M|%Y.%m.%d|%A'`;

export const className = `
  top: 64px;
  left: 32px;
  width: 260px;
  padding: 18px 22px;
  box-sizing: border-box;
  color: #cdd6f4;
  font-family: "MesloLGS Nerd Font Mono", monospace;
  background: rgba(30, 30, 46, 0.72);
  backdrop-filter: blur(24px) saturate(140%);
  -webkit-backdrop-filter: blur(24px) saturate(140%);
  border: 1px solid rgba(203, 166, 247, 0.28);
  border-radius: 12px;
  .time { font-size: 64px; font-weight: 700; line-height: 1; color: #cba6f7; letter-spacing: 2px; }
  .date { margin-top: 10px; font-size: 14px; color: #a6adc8; }
  .date b { color: #89b4fa; font-weight: 600; }
`;

export const render = ({ output }) => {
  const [time, date, day] = (output || '--:--|--|--').trim().split('|');
  return (
    <div>
      <div className="time">{time}</div>
      <div className="date">{date} <b>{day}</b></div>
    </div>
  );
};
