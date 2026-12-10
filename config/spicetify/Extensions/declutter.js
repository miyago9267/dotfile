(function declutter() {
  if (!document.head) return setTimeout(declutter, 300);
  const hide = [
    '[data-testid="home-ads-container"]',
    '[data-testid="home-ad-card"]',
    '[data-testid="home-dsa-message-banner"]',
    '[data-testid="concert-promo"]',
    '[data-testid="on-tour-card"]',
    '[data-testid="artist-pick-merch-container"]',
    '[data-testid="merch-artist-pick-comment"]',
    '[data-testid="friend-activity-button"]',
    'section:has(> [data-testid="home-ads-container"])',
  ];
  const style = document.createElement("style");
  style.id = "declutter";
  style.textContent = `${hide.join(",\n")} { display: none !important; }`;
  document.head.appendChild(style);
})();
