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
    'div:has(> [aria-label="首頁篩選器"])',
    "section.view-homeShortcutsGrid-shortcuts > *",
  ];
  const style = document.createElement("style");
  style.id = "declutter";
  style.textContent = `${hide.join(",\n")} { display: none !important; }
#Desktop_LeftSidebar_Id, #Desktop_LeftSidebar_Id > nav, #Desktop_LeftSidebar_Id > nav > div, .main-yourLibraryX-entryPoints { overflow: visible !important; }`;
  document.head.appendChild(style);
  const tagRoots = () => {
    const main = document.getElementById("main-view");
    const nav = document.querySelector("#Desktop_LeftSidebar_Id > nav");
    const lib = nav && nav.querySelector(".YourLibraryX");
    const pairs = [
      [nav, "Root__nav-bar"],
      [lib, "main-yourLibraryX-entryPoints"],
      [lib && lib.querySelector("header") && lib.querySelector("header").parentElement.nextElementSibling, "main-yourLibraryX-libraryContainer"],
      [document.getElementById("global-nav-bar"), "Root__globalNav"],
      [main, "Root__main-view"],
      [main && main.nextElementSibling, "Root__right-sidebar"],
    ];
    for (const [el, cls] of pairs) if (el && !el.classList.contains(cls)) el.classList.add(cls);
  };
  tagRoots();
  new MutationObserver(tagRoots).observe(document.body, { childList: true, subtree: true, attributes: true, attributeFilter: ["class"] });
})();
