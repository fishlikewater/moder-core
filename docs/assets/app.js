(() => {
  const root = document.documentElement;
  const header = document.querySelector(".site-header");
  const navToggle = document.querySelector(".nav-toggle");
  const nav = document.getElementById("site-nav");

  const closeNav = (restoreFocus = false) => {
    if (!navToggle || !nav) {
      return;
    }
    nav.classList.remove("is-open");
    navToggle.classList.remove("is-open");
    navToggle.setAttribute("aria-expanded", "false");
    navToggle.setAttribute("aria-label", "打开导航");
    navToggle.setAttribute("title", "打开导航");
    if (restoreFocus) {
      navToggle.focus();
    }
  };

  if (navToggle && nav) {
    navToggle.setAttribute("aria-label", "打开导航");
    navToggle.setAttribute("title", "打开导航");
    navToggle.addEventListener("click", () => {
      const open = nav.classList.toggle("is-open");
      navToggle.classList.toggle("is-open", open);
      navToggle.setAttribute("aria-expanded", String(open));
      navToggle.setAttribute("aria-label", open ? "关闭导航" : "打开导航");
      navToggle.setAttribute("title", open ? "关闭导航" : "打开导航");
    });

    nav.querySelectorAll("a").forEach((link) => {
      link.addEventListener("click", () => closeNav());
    });

    document.addEventListener("keydown", (event) => {
      if (event.key === "Escape" && nav.classList.contains("is-open")) {
        closeNav(true);
      }
    });

    document.addEventListener("click", (event) => {
      if (
        nav.classList.contains("is-open") &&
        header &&
        !header.contains(event.target)
      ) {
        closeNav();
      }
    });

    const desktop = window.matchMedia("(min-width: 901px)");
    const closeAtDesktop = (event) => {
      if (event.matches) {
        closeNav();
      }
    };
    if (desktop.addEventListener) {
      desktop.addEventListener("change", closeAtDesktop);
    } else if (desktop.addListener) {
      desktop.addListener(closeAtDesktop);
    }
  }

  const syncHeader = () => {
    if (header) {
      header.classList.toggle("is-scrolled", window.scrollY > 8);
    }
  };
  syncHeader();
  window.addEventListener("scroll", syncHeader, { passive: true });

  if (!root.dataset.theme) {
    try {
      const savedTheme = localStorage.getItem("moder-theme");
      if (savedTheme === "light" || savedTheme === "dark") {
        root.dataset.theme = savedTheme;
      }
    } catch {}
  }
  const systemLight = window.matchMedia("(prefers-color-scheme: light)");
  const themeMeta = document.querySelector('meta[name="theme-color"]');
  const currentTheme = () =>
    root.dataset.theme || (systemLight.matches ? "light" : "dark");

  const themeButtons = document.querySelectorAll("[data-theme-toggle]");
  const syncTheme = () => {
    const theme = currentTheme();
    const next = theme === "dark" ? "浅色" : "深色";
    themeButtons.forEach((button) => {
      button.setAttribute("aria-label", `切换到${next}主题`);
      button.setAttribute("title", `切换到${next}主题`);
    });
    if (themeMeta) {
      const background = getComputedStyle(root).getPropertyValue("--bg").trim();
      themeMeta.setAttribute("content", background || (theme === "light" ? "#e8ede9" : "#121614"));
    }
  };

  themeButtons.forEach((button) => {
    button.addEventListener("click", () => {
      const next = currentTheme() === "dark" ? "light" : "dark";
      root.dataset.theme = next;
      try {
        localStorage.setItem("moder-theme", next);
      } catch {
        // Theme persistence is optional.
      }
      syncTheme();
    });
  });
  syncTheme();

  const onSystemThemeChange = () => {
    if (!root.dataset.theme) {
      syncTheme();
    }
  };
  if (systemLight.addEventListener) {
    systemLight.addEventListener("change", onSystemThemeChange);
  } else if (systemLight.addListener) {
    systemLight.addListener(onSystemThemeChange);
  }

  document.querySelectorAll("[data-tabs]").forEach((tabs) => {
    const buttons = [...tabs.querySelectorAll('[role="tab"]')];
    const panels = [...tabs.querySelectorAll('[role="tabpanel"]')];
    if (buttons.length === 0) {
      return;
    }

    const activate = (tabName, focusButton = false) => {
      buttons.forEach((button) => {
        const active = button.dataset.tab === tabName;
        button.classList.toggle("is-active", active);
        button.setAttribute("aria-selected", String(active));
        button.tabIndex = active ? 0 : -1;
        if (active && focusButton) {
          button.focus();
        }
      });
      panels.forEach((panel) => {
        const active = panel.dataset.panel === tabName;
        panel.classList.toggle("is-active", active);
        panel.hidden = !active;
      });
    };

    buttons.forEach((button, index) => {
      button.addEventListener("click", () => activate(button.dataset.tab));
      button.addEventListener("keydown", (event) => {
        let nextIndex;
        if (event.key === "ArrowRight") {
          nextIndex = (index + 1) % buttons.length;
        } else if (event.key === "ArrowLeft") {
          nextIndex = (index - 1 + buttons.length) % buttons.length;
        } else if (event.key === "Home") {
          nextIndex = 0;
        } else if (event.key === "End") {
          nextIndex = buttons.length - 1;
        } else {
          return;
        }
        event.preventDefault();
        activate(buttons[nextIndex].dataset.tab, true);
      });
    });

    const initial = buttons.find((button) => button.classList.contains("is-active")) || buttons[0];
    activate(initial.dataset.tab);
  });

  const copyText = async (text) => {
    if (navigator.clipboard && window.isSecureContext) {
      try {
        await navigator.clipboard.writeText(text);
        return;
      } catch {}
    }
    const area = document.createElement("textarea");
    area.value = text;
    area.setAttribute("readonly", "");
    area.setAttribute("aria-hidden", "true");
    area.style.position = "fixed";
    area.style.opacity = "0";
    document.body.appendChild(area);
    area.select();
    const copied = document.execCommand("copy");
    area.remove();
    if (!copied) {
      throw new Error("Copy command failed");
    }
  };

  const liveRegion = document.createElement("span");
  liveRegion.className = "sr-only";
  liveRegion.setAttribute("role", "status");
  liveRegion.setAttribute("aria-live", "polite");
  document.body.appendChild(liveRegion);

  document.querySelectorAll("[data-copy-target]").forEach((button) => {
    const target = document.getElementById(button.dataset.copyTarget);
    if (!target) {
      return;
    }
    const originalLabel = button.textContent.trim() || "复制";
    const originalAria = button.getAttribute("aria-label") || "复制代码";
    let timer;

    button.addEventListener("click", async () => {
      try {
        await copyText(target.textContent.trimEnd());
        button.textContent = "已复制";
        button.setAttribute("aria-label", "已复制");
        button.classList.add("is-copied");
        liveRegion.textContent = "代码已复制到剪贴板";
      } catch {
        button.textContent = "复制失败";
        button.setAttribute("aria-label", "复制失败，请手动选择代码");
        button.classList.remove("is-copied");
        liveRegion.textContent = "复制失败，请手动选择代码";
      }
      window.clearTimeout(timer);
      timer = window.setTimeout(
        () => {
          button.textContent = originalLabel;
          button.setAttribute("aria-label", originalAria);
          button.classList.remove("is-copied");
          liveRegion.textContent = "";
        },
        button.classList.contains("is-copied") ? 1600 : 2200,
      );
    });
  });

  const navLinks = [...document.querySelectorAll(".site-nav a[href^='#']")];
  const sections = navLinks
    .map((link) => document.querySelector(link.getAttribute("href")))
    .filter(Boolean);

  const setCurrentNav = (id) => {
    navLinks.forEach((link) => {
      if (link.getAttribute("href") === `#${id}`) {
        link.setAttribute("aria-current", "location");
      } else {
        link.removeAttribute("aria-current");
      }
    });
  };

  navLinks.forEach((link) => {
    link.addEventListener("click", () => {
      setCurrentNav(link.getAttribute("href").slice(1));
    });
  });

  if ("IntersectionObserver" in window && sections.length > 0) {
    const observer = new IntersectionObserver(
      (entries) => {
        entries.forEach((entry) => {
          if (entry.isIntersecting) {
            setCurrentNav(entry.target.id);
          }
        });
      },
      { rootMargin: "-30% 0px -60% 0px", threshold: 0 },
    );
    sections.forEach((section) => observer.observe(section));
  }
})();
