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
  const hero = document.querySelector(".hero");
  const display = document.querySelector("[data-display]");
  if (!hero || !display) return;

  const pointer = display.querySelector("[data-pointer]");
  const ripple = display.querySelector("[data-ripple]");
  const caption = document.querySelector("[data-caption]");
  const chips = [...document.querySelectorAll("[data-scene-index]")];
  const npFill = display.querySelector("[data-np-fill]");
  const npElapsed = display.querySelector("[data-np-elapsed]");
  const npRemaining = display.querySelector("[data-np-remaining]");
  const chargeFill = display.querySelector("[data-charge-fill]");
  const chargeText = display.querySelector("[data-charge-text]");
  const timerRing = display.querySelector("[data-timer-ring]");
  const timerText = display.querySelector("[data-timer-text]");

  // Pointer targets in stage units: x from the display's centre, y from its top edge.
  // The desktop file and resting spot come from CSS so they adapt to the stage size.
  const cssPos = (name) => {
    const style = getComputedStyle(display);
    return [parseFloat(style.getPropertyValue(`--${name}-x`)), parseFloat(style.getPropertyValue(`--${name}-y`))];
  };
  const POS = {
    get rest() { return cssPos("rest"); },
    get file() { const [x, y] = cssPos("file"); return [x + 0.4, y + 3.2]; },
    notch: [0.6, 1.4],
    drop: [1.4, 9],
    clip: [1, 11],
    join: [18, 11.5],
  };
  const RING = 50.27; // circumference of the timer ring (r = 8)

  const fmt = (seconds) => `${Math.floor(seconds / 60)}:${String(Math.floor(seconds % 60)).padStart(2, "0")}`;
  const setState = (state) => { display.dataset.state = state; };
  const movePointer = ([x, y]) => {
    pointer.style.setProperty("--px", x);
    pointer.style.setProperty("--py", y);
  };
  const restartClass = (el, name) => {
    el.classList.remove(name);
    void el.offsetWidth; // restart the CSS animation
    el.classList.add(name);
  };
  const say = (text) => {
    if (caption.textContent === text) return;
    caption.classList.add("swap");
    setTimeout(() => {
      caption.textContent = text;
      caption.classList.remove("swap");
    }, 200);
  };

  // Live readouts --------------------------------------------------------------
  const music = { elapsed: 72, total: 223 };
  const charge = { level: 78 };
  const timer = { left: 1500, total: 1500 };
  const renderMusic = () => {
    npElapsed.textContent = fmt(music.elapsed);
    npRemaining.textContent = `-${fmt(music.total - music.elapsed)}`;
    npFill.style.transform = `scaleX(${music.elapsed / music.total})`;
  };
  const renderCharge = () => {
    chargeText.textContent = `${charge.level}%`;
    chargeFill.style.transform = `scaleX(${charge.level / 100})`;
  };
  const renderTimer = () => {
    timerText.textContent = fmt(timer.left);
    timerRing.style.strokeDashoffset = `${RING * (1 - timer.left / timer.total)}`;
  };

  if (reducedMotion) {
    // No autoplay: each chip simply shows that scene's resting state.
    const still = [
      { state: "expanded-music", text: "Music, right in the notch." },
      { state: "peek-charge", text: "A pill shows the charge when you plug in." },
      { state: "expanded-shelf", text: "Files wait on the shelf, ready to AirDrop." },
      { state: "expanded-clipboard", text: "Your recent copies, one click away." },
      { state: "expanded-calendar", text: "Join your next meeting from the notch." },
      { state: "peek-timer", text: "Focus sessions count down in the wings." },
    ];
    charge.level = 82;
    renderMusic(); renderCharge(); renderTimer();
    const show = (index) => {
      chips.forEach((chip, i) => {
        chip.classList.toggle("is-active", i === index);
        chip.setAttribute("aria-pressed", String(i === index));
      });
      setState(still[index].state);
      display.classList.toggle("dropped", still[index].state === "expanded-shelf");
      caption.textContent = still[index].text;
    };
    chips.forEach((chip, i) => chip.addEventListener("click", () => show(i)));
    show(0);
    return;
  }

  // Pause-aware clock ------------------------------------------------------------
  // The timeline only advances while the stage is on screen and the tab is visible.
  let visible = false;
  let waiters = [];
  const isRunning = () => visible && !document.hidden;
  const syncRunning = () => {
    hero.classList.toggle("is-paused", !isRunning());
    if (!isRunning()) return;
    const ready = waiters;
    waiters = [];
    ready.forEach((resolve) => resolve());
  };
  const whenRunning = () => (isRunning() ? Promise.resolve() : new Promise((resolve) => waiters.push(resolve)));
  new IntersectionObserver(([entry]) => {
    visible = entry.isIntersecting;
    syncRunning();
  }, { threshold: 0.2 }).observe(display);
  document.addEventListener("visibilitychange", syncRunning);

  // Each play() bumps the generation; waits from an older generation throw to unwind.
  class Cancelled extends Error {}
  let generation = 0;
  const wait = async (ms, gen) => {
    let left = ms;
    while (left > 0) {
      await whenRunning();
      if (gen !== generation) throw new Cancelled();
      const slice = Math.min(left, 100);
      await new Promise((resolve) => setTimeout(resolve, slice));
      left -= slice;
    }
    if (gen !== generation) throw new Cancelled();
  };

  const tickers = new Set();
  const every = (ms, fn) => tickers.add(setInterval(() => { if (isRunning()) fn(); }, ms));
  const stopTickers = () => { tickers.forEach(clearInterval); tickers.clear(); };

  const click = async (gen) => {
    pointer.classList.add("press");
    restartClass(ripple, "go");
    await wait(140, gen);
    pointer.classList.remove("press");
  };

  // Scenes -------------------------------------------------------------------------
  // `duration` must equal the sum of the scene's waits; it drives the chip's progress bar.
  const scenes = [
    {
      duration: 9000,
      async run(gen) {
        say("Hover the notch to peek.");
        await wait(500, gen);
        movePointer(POS.notch);
        await wait(1000, gen);
        setState("peek-music");
        await wait(1300, gen);
        say("Click to expand.");
        await click(gen);
        setState("expanded-music");
        restartClass(display, "glinting");
        renderMusic();
        every(1000, () => {
          music.elapsed = Math.min(music.total, music.elapsed + 1);
          renderMusic();
        });
        await wait(3700, gen);
        say("Move away and it tucks back in.");
        movePointer(POS.rest);
        await wait(700, gen);
        stopTickers();
        setState("peek-music");
        await wait(1100, gen);
        setState("idle");
        await wait(560, gen);
      },
    },
    {
      duration: 5000,
      async run(gen) {
        say("Plug in, and a pill shows the charge.");
        charge.level = 78;
        renderCharge();
        await wait(500, gen);
        setState("peek-charge");
        every(420, () => {
          if (charge.level < 82) {
            charge.level += 1;
            renderCharge();
          }
        });
        await wait(3200, gen);
        stopTickers();
        setState("idle");
        await wait(1300, gen);
      },
    },
    {
      duration: 7800,
      async run(gen) {
        say("Drag a file onto the notch to shelve it.");
        await wait(300, gen);
        movePointer(POS.file);
        await wait(1100, gen);
        pointer.classList.add("press", "dragging");
        display.classList.add("dragging");
        await wait(350, gen);
        movePointer(POS.drop);
        await wait(450, gen);
        setState("expanded-shelf");
        display.classList.add("drop-hot");
        await wait(700, gen);
        pointer.classList.remove("press");
        pointer.classList.add("dropping");
        display.classList.remove("drop-hot");
        display.classList.add("dropped");
        say("Shelved. AirDrop it or drag it back out.");
        await wait(400, gen);
        pointer.classList.remove("dragging", "dropping");
        display.classList.remove("dragging");
        await wait(2400, gen);
        movePointer(POS.rest);
        await wait(800, gen);
        setState("idle");
        await wait(700, gen);
        display.classList.remove("dropped");
        await wait(600, gen);
      },
    },
    {
      duration: 6400,
      async run(gen) {
        say("Everything you copy waits in the clipboard.");
        await wait(300, gen);
        movePointer(POS.notch);
        await wait(1000, gen);
        setState("expanded-clipboard");
        await wait(1200, gen);
        movePointer(POS.clip);
        await wait(1000, gen);
        say("Click a card to copy it again.");
        await click(gen);
        display.classList.add("picked");
        await wait(1500, gen);
        movePointer(POS.rest);
        setState("idle");
        await wait(1260, gen);
        display.classList.remove("picked");
      },
    },
    {
      duration: 7000,
      async run(gen) {
        say("A meeting is about to start.");
        await wait(300, gen);
        setState("peek-meeting");
        await wait(1200, gen);
        movePointer(POS.notch);
        await wait(1000, gen);
        await click(gen);
        setState("expanded-calendar");
        await wait(900, gen);
        say("Join it straight from the notch.");
        movePointer(POS.join);
        await wait(1000, gen);
        await click(gen);
        await wait(700, gen);
        movePointer(POS.rest);
        setState("idle");
        await wait(620, gen);
      },
    },
    {
      duration: 5600,
      async run(gen) {
        say("Focus sessions count down in the wings.");
        timer.left = timer.total;
        renderTimer();
        await wait(400, gen);
        setState("peek-timer");
        every(1000, () => {
          timer.left = Math.max(0, timer.left - 1);
          renderTimer();
        });
        await wait(4200, gen);
        stopTickers();
        setState("idle");
        await wait(1000, gen);
      },
    },
  ];

  const activate = (index) => {
    chips.forEach((chip, i) => {
      const active = i === index;
      chip.setAttribute("aria-pressed", String(active));
      chip.style.setProperty("--dur", `${scenes[i].duration}ms`);
      chip.classList.remove("is-active");
      if (active) {
        void chip.offsetWidth; // restart the progress bar
        chip.classList.add("is-active");
      }
    });
  };

  const resetStage = () => {
    stopTickers();
    setState("idle");
    display.classList.remove("dropped", "drop-hot", "dragging", "glinting", "picked");
    pointer.classList.remove("press", "dragging", "dropping");
    movePointer(POS.rest);
    music.elapsed = 72;
    renderMusic();
  };

  async function play(start) {
    const gen = ++generation;
    resetStage();
    let index = start;
    try {
      for (;;) {
        activate(index);
        await scenes[index].run(gen);
        index = (index + 1) % scenes.length;
      }
    } catch (error) {
      if (!(error instanceof Cancelled)) throw error;
    }
  }

  chips.forEach((chip, i) => chip.addEventListener("click", () => play(i)));
  renderMusic(); renderCharge(); renderTimer();
  setTimeout(() => play(0), 900); // let the hero reveal settle first
})();
