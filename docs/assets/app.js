(() => {
  const root = document.documentElement;

  const header = document.querySelector(".site-header");
  const navToggle = document.querySelector(".nav-toggle");
  const nav = document.getElementById("site-nav");

  const closeNav = () => {
    if (!navToggle || !nav) {
      return;
    }
    nav.classList.remove("is-open");
    navToggle.classList.remove("is-open");
    navToggle.setAttribute("aria-expanded", "false");
  };

  if (navToggle && nav) {
    navToggle.addEventListener("click", () => {
      const open = nav.classList.toggle("is-open");
      navToggle.classList.toggle("is-open", open);
      navToggle.setAttribute("aria-expanded", String(open));
    });

    nav.querySelectorAll("a").forEach((link) => {
      link.addEventListener("click", closeNav);
    });

    document.addEventListener("keydown", (event) => {
      if (event.key === "Escape") {
        closeNav();
      }
    });
  }

  const syncHeader = () => {
    if (header) {
      header.classList.toggle("is-scrolled", window.scrollY > 8);
    }
  };
  syncHeader();
  window.addEventListener("scroll", syncHeader, { passive: true });

  const systemLight = window.matchMedia("(prefers-color-scheme: light)");
  const currentTheme = () =>
    root.dataset.theme || (systemLight.matches ? "light" : "dark");

  const themeButtons = document.querySelectorAll("[data-theme-toggle]");
  const syncThemeButtons = () => {
    const next = currentTheme() === "dark" ? "浅色" : "深色";
    themeButtons.forEach((button) => {
      button.setAttribute("aria-label", `切换到${next}主题`);
      button.setAttribute("title", `切换到${next}主题`);
    });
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
      syncThemeButtons();
    });
  });
  syncThemeButtons();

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
        panel.classList.toggle("is-active", panel.dataset.panel === tabName);
      });
    };

    buttons.forEach((button, index) => {
      button.addEventListener("click", () => activate(button.dataset.tab));
      button.addEventListener("keydown", (event) => {
        if (event.key !== "ArrowRight" && event.key !== "ArrowLeft") {
          return;
        }
        event.preventDefault();
        const offset = event.key === "ArrowRight" ? 1 : -1;
        const next = buttons[(index + offset + buttons.length) % buttons.length];
        activate(next.dataset.tab, true);
      });
    });
  });

  const copyText = async (text) => {
    if (navigator.clipboard && window.isSecureContext) {
      await navigator.clipboard.writeText(text);
      return;
    }
    const area = document.createElement("textarea");
    area.value = text;
    area.setAttribute("readonly", "");
    area.style.position = "fixed";
    area.style.opacity = "0";
    document.body.appendChild(area);
    area.select();
    document.execCommand("copy");
    area.remove();
  };

  document.querySelectorAll("pre[data-copy]").forEach((pre) => {
    const shell = document.createElement("div");
    shell.className = "code-shell";
    pre.parentNode.insertBefore(shell, pre);
    shell.appendChild(pre);

    const button = document.createElement("button");
    button.type = "button";
    button.className = "copy-button";
    button.textContent = "复制";
    button.setAttribute("aria-label", "复制代码");
    shell.appendChild(button);

    let timer;
    button.addEventListener("click", async () => {
      try {
        await copyText(pre.innerText.trimEnd());
        button.textContent = "已复制";
        button.classList.add("is-copied");
      } catch {
        button.textContent = "复制失败";
      }
      window.clearTimeout(timer);
      timer = window.setTimeout(() => {
        button.textContent = "复制";
        button.classList.remove("is-copied");
      }, 1600);
    });
  });

  const navLinks = [...document.querySelectorAll(".site-nav a[href^='#']")];
  const sections = navLinks
    .map((link) => document.querySelector(link.getAttribute("href")))
    .filter(Boolean);

  if ("IntersectionObserver" in window && sections.length > 0) {
    const observer = new IntersectionObserver(
      (entries) => {
        entries.forEach((entry) => {
          if (!entry.isIntersecting) {
            return;
          }
          navLinks.forEach((link) => {
            if (link.getAttribute("href") === `#${entry.target.id}`) {
              link.setAttribute("aria-current", "location");
            } else {
              link.removeAttribute("aria-current");
            }
          });
        });
      },
      { rootMargin: "-35% 0px -55% 0px", threshold: 0 },
    );
    sections.forEach((section) => observer.observe(section));
  }
})();
