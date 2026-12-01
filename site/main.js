// Bezel launch site — scroll reveals, count-up stats, and the hero island timeline.
(() => {
  "use strict";

  const reducedMotion = window.matchMedia("(prefers-reduced-motion: reduce)").matches;

  /* ---------- Nav border on scroll ---------- */
  const nav = document.querySelector(".nav");
  const onScroll = () => nav.classList.toggle("scrolled", window.scrollY > 8);
  window.addEventListener("scroll", onScroll, { passive: true });
  onScroll();

  /* ---------- Reveal on load / scroll ---------- */
  // The hero is above the fold, so it animates in on load without waiting for an observer.
  const heroReveals = document.querySelectorAll(".hero .reveal");
  const reveals = document.querySelectorAll(".reveal:not(.hero .reveal)");
  requestAnimationFrame(() => {
    requestAnimationFrame(() => heroReveals.forEach((el) => el.classList.add("is-in")));
  });
  if (reducedMotion || !("IntersectionObserver" in window)) {
    reveals.forEach((el) => el.classList.add("is-in"));
  } else {
    const revealObserver = new IntersectionObserver(
      (entries) => {
        for (const entry of entries) {
          if (entry.isIntersecting) {
            entry.target.classList.add("is-in");
            revealObserver.unobserve(entry.target);
          }
        }
      },
      { rootMargin: "0px 0px -8% 0px", threshold: 0.12 }
    );
    reveals.forEach((el) => revealObserver.observe(el));
  }

  /* ---------- Count-up stats ---------- */
  const counters = document.querySelectorAll("[data-count]");
  const setFinal = (el) => {
    const decimals = Number(el.dataset.decimals || 0);
    el.textContent = Number(el.dataset.count).toFixed(decimals);
  };
  const countUp = (el) => {
    const target = Number(el.dataset.count);
    const decimals = Number(el.dataset.decimals || 0);
    const duration = 1400;
    const start = performance.now();
    const tick = (now) => {
      const t = Math.min(1, (now - start) / duration);
      const eased = 1 - Math.pow(1 - t, 4);
      el.textContent = (target * eased).toFixed(decimals);
      if (t < 1) requestAnimationFrame(tick);
    };
    requestAnimationFrame(tick);
  };
  if (reducedMotion || !("IntersectionObserver" in window)) {
    counters.forEach(setFinal);
  } else {
    const countObserver = new IntersectionObserver(
      (entries) => {
        for (const entry of entries) {
          if (entry.isIntersecting) {
            countUp(entry.target);
            countObserver.unobserve(entry.target);
          }
        }
      },
      { threshold: 0.6 }
    );
    counters.forEach((el) => countObserver.observe(el));
  }

  /* ---------- Hero island timeline ---------- */
  const scene = document.querySelector("[data-scene]");
  const island = document.querySelector("[data-island]");
  const cursor = document.querySelector("[data-cursor]");
  const ripple = document.querySelector("[data-ripple]");
  const file = document.querySelector("[data-file]");
  const caption = document.querySelector("[data-caption]");
  if (!scene || !island) return;

  if (reducedMotion) {
    island.dataset.state = "expanded-music";
    caption.textContent = "Music, files and timers — right in the notch.";
    return;
  }

  // The timeline only advances while the stage is on screen and the tab is visible.
  let visible = false;
  let resumeWaiters = [];
  const isRunning = () => visible && !document.hidden;
  const notifyIfRunning = () => {
    if (!isRunning()) return;
    const waiters = resumeWaiters;
    resumeWaiters = [];
    waiters.forEach((resolve) => resolve());
  };
  const whenRunning = () => (isRunning() ? Promise.resolve() : new Promise((r) => resumeWaiters.push(r)));

  new IntersectionObserver(
    ([entry]) => {
      visible = entry.isIntersecting;
      notifyIfRunning();
    },
    { threshold: 0.25 }
  ).observe(scene);
  document.addEventListener("visibilitychange", notifyIfRunning);

  const wait = async (ms) => {
    await whenRunning();
    await new Promise((r) => setTimeout(r, ms));
    await whenRunning();
  };

  const setState = (state) => { island.dataset.state = state; };
  const say = (text) => {
    caption.style.opacity = "0";
    setTimeout(() => {
      caption.textContent = text;
      caption.style.opacity = "1";
    }, 180);
  };
  const moveCursor = (x, y) => {
    cursor.style.left = `${x}%`;
    cursor.style.top = `${y}%`;
  };
  const moveFile = (x, y) => {
    file.style.left = `${x}%`;
    file.style.top = `${y}%`;
  };
  const click = async () => {
    cursor.classList.add("press");
    ripple.style.left = cursor.style.left;
    ripple.style.top = cursor.style.top;
    ripple.classList.remove("go");
    void ripple.offsetWidth; // restart the animation
    ripple.classList.add("go");
    await wait(150);
    cursor.classList.remove("press");
  };
  const resetFile = () => {
    file.style.transition = "none";
    file.classList.remove("dragging", "gone");
    file.style.opacity = "0";
    moveFile(78, 58);
    void file.offsetWidth;
    file.style.transition = "";
    file.style.opacity = "";
  };

  // Notch sits at the top-center; the cursor tip is its top-left corner.
  const NOTCH = { x: 50.4, y: 1.0 };

  async function musicScene() {
    say("Hover to peek.");
    moveCursor(NOTCH.x, NOTCH.y);
    await wait(1050);
    setState("peek-music");
    await wait(1300);

    say("Click to expand.");
    await click();
    setState("expanded-music");
    await wait(3600);

    say("Move away and it tucks back in.");
    moveCursor(63, 46);
    await wait(750);
    setState("peek-music");
    await wait(1700);
    setState("idle");
    await wait(900);
  }

  async function chargeScene() {
    say("Plug in, and a pill lets you know.");
    await wait(400);
    setState("peek-charge");
    await wait(2500);
    setState("idle");
    await wait(900);
  }

  async function shelfScene() {
    say("Drag files onto the notch to shelve them.");
    moveCursor(78.6, 58.6);
    await wait(1050);
    cursor.classList.add("press");
    file.classList.add("dragging");
    await wait(250);

    moveCursor(NOTCH.x + 1, 9);
    moveFile(NOTCH.x, 9);
    await wait(550);
    setState("expanded-shelf");
    await wait(650);

    cursor.classList.remove("press");
    file.classList.add("gone");
    island.classList.add("dropped");
    await wait(2600);

    say("Drag it back out whenever you need it.");
    moveCursor(66, 50);
    await wait(900);
    setState("idle");
    island.classList.remove("dropped");
    await wait(700);
    resetFile();
    moveCursor(70, 72);
    await wait(1100);
  }

  async function run() {
    await wait(1100); // let the hero reveal finish
    island.classList.add("pop");
    await wait(700);
    for (;;) {
      await musicScene();
      await chargeScene();
      await shelfScene();
    }
  }

  run();
})();
