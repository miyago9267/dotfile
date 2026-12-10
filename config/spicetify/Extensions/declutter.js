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
    "#Desktop_LeftSidebar_Id",
    "#Desktop_LeftSidebar_Id + div",
    'div:has(> [aria-label="首頁篩選器"])',
    "section.view-homeShortcutsGrid-shortcuts",
  ];
  const style = document.createElement("style");
  style.id = "declutter";
  style.textContent = `${hide.join(",\n")} { display: none !important; }
div:has(> #Desktop_LeftSidebar_Id) { grid-template-columns: 0 1fr auto !important; column-gap: 0 !important; }`;
  document.head.appendChild(style);
})();
