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
    'div:has(> [aria-label="首頁篩選器"])',
    "section.view-homeShortcutsGrid-shortcuts",
  ];
  const style = document.createElement("style");
  style.id = "declutter";
  style.textContent = `${hide.join(",\n")} { display: none !important; }
div:has(> #Desktop_LeftSidebar_Id) { grid-template-columns: 0 1fr auto !important; column-gap: 0 !important; }`;
  document.head.appendChild(style);
  const tagRoots = () => {
    const main = document.getElementById("main-view");
    const pairs = [
      [document.getElementById("global-nav-bar"), "Root__globalNav"],
      [main, "Root__main-view"],
      [main && main.nextElementSibling, "Root__right-sidebar"],
    ];
    for (const [el, cls] of pairs) if (el && !el.classList.contains(cls)) el.classList.add(cls);
  };
  tagRoots();
  new MutationObserver(tagRoots).observe(document.body, { childList: true, subtree: true, attributes: true, attributeFilter: ["class"] });
})();
