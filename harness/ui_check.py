#!/usr/bin/env python3
"""Mobiler UI-Check für Mark-a-Spot (Playwright/Chromium).

Prüft die Bürger-UI (/ = Nuxt-PWA) bei 320 / 360 / 375 / 390 / 414 / 430 px:
  - kein horizontales Scrollen (scrollWidth ≤ innerWidth, scrollX bleibt 0)
  - Eingabefelder sichtbar ≥ 16px Schrift (kein iOS-Safari-Auto-Zoom)
  - keine sichtbaren Überläufer außerhalb gekapselter Scroller
  - Home + Report-Formular laden ohne Page-Errors; Screenshots optional
  - CSS-Härtung (overflow-x: clip / overscroll-behavior-x) wird als Info
    berichtet – die UI ist ein Upstream-Image und wird nicht gepatcht.

Usage:
  BASE_URL=http://10.120.1.240:8080 SHOTS_DIR=/tmp/markaspot-shots \
    python3 harness/ui_check.py
"""

from __future__ import annotations

import os
import sys
from pathlib import Path

from playwright.sync_api import sync_playwright

BASE = os.environ.get("BASE_URL", "http://127.0.0.1:8080").rstrip("/")
SHOTS = os.environ.get("SHOTS_DIR", "")
WIDTHS = [320, 360, 375, 390, 414, 430]
HEIGHT = 844

CHECK_JS = r"""
() => {
  const iw = window.innerWidth;
  const de = document.documentElement;
  const body = document.body;
  const out = {
    iw,
    scrollWidth: de.scrollWidth,
    bodyScrollWidth: body.scrollWidth,
    scrollX: 0,
    htmlOverflowX: getComputedStyle(de).overflowX,
    htmlOverscrollX: getComputedStyle(de).overscrollBehaviorX,
    smallInputs: [],
    overflowing: [],
  };
  window.scrollTo(200, 0);
  out.scrollX = window.scrollX;

  const visible = (el) => {
    const r = el.getBoundingClientRect();
    // sr-only/Skip-Links sind 1x1 px groß und absichtlich außerhalb (clip)
    if (r.width <= 2 || r.height <= 2) return false;
    const cs = getComputedStyle(el);
    if ((el.className || "").toString().includes("sr-only")) return false;
    return cs.visibility !== "hidden" && cs.display !== "none" && parseFloat(cs.opacity) > 0;
  };

  for (const el of document.querySelectorAll("input, select, textarea")) {
    if (!visible(el)) continue;
    if (["checkbox", "radio", "hidden", "file"].includes((el.type || "").toLowerCase())) continue;
    const fs = parseFloat(getComputedStyle(el).fontSize);
    if (fs < 16) out.smallInputs.push({id: el.id, type: el.type, fontSize: fs});
  }

  const inScroller = (el) => {
    let p = el.parentElement;
    while (p && p !== body) {
      const cs = getComputedStyle(p);
      if (["auto", "scroll"].includes(cs.overflowX) && p.scrollWidth > p.clientWidth + 1) return true;
      p = p.parentElement;
    }
    return false;
  };

  for (const el of document.querySelectorAll("body *")) {
    if (!visible(el)) continue;
    const r = el.getBoundingClientRect();
    if (r.right > iw + 0.5 || r.left < -0.5) {
      if (!inScroller(el)) {
        out.overflowing.push({
          tag: el.tagName,
          cls: (el.className || "").toString().slice(0, 60),
          text: (el.textContent || "").trim().slice(0, 40),
          left: Math.round(r.left),
          right: Math.round(r.right),
        });
      }
    }
  }
  return out;
}
"""


def check_page(page, name, errors, report):
    for width in WIDTHS:
        page.set_viewport_size({"width": width, "height": HEIGHT})
        page.wait_for_timeout(200)
        res = page.evaluate(CHECK_JS)
        problems = []
        notes = []
        if res["scrollWidth"] > width + 1 or res["bodyScrollWidth"] > width + 1:
            problems.append(
                f"horizontal overflow: doc={res['scrollWidth']} body={res['bodyScrollWidth']} (vw={width})"
            )
        if res["scrollX"] != 0:
            problems.append(f"scrollX={res['scrollX']}")
        if res["smallInputs"]:
            problems.append(f"inputs <16px: {res['smallInputs'][:4]}")
        if res["overflowing"]:
            problems.append(f"overflowing: {res['overflowing'][:5]}")
        # Upstream-CSS nur als Info (Prebuilt-Image, nicht patchbar)
        if res["htmlOverflowX"] == "clip":
            pass
        else:
            notes.append(f"html overflow-x={res['htmlOverflowX']}")
        if res["htmlOverscrollX"] == "none":
            pass
        else:
            notes.append(f"overscroll-behavior-x={res['htmlOverscrollX']}")
        line = f"[{'OK  ' if not problems else 'FAIL'}] {name} @ {width}px"
        if notes:
            line += " (Info: " + ", ".join(notes) + ")"
        if problems:
            line += " :: " + " | ".join(problems)
            errors.append(f"{name}@{width}: " + " | ".join(problems))
        report.append(line)


def screenshot(page, name, width=390, height=HEIGHT):
    if not SHOTS:
        return
    Path(SHOTS).mkdir(parents=True, exist_ok=True)
    page.set_viewport_size({"width": width, "height": height})
    page.wait_for_timeout(250)
    page.screenshot(path=str(Path(SHOTS) / f"{name}-{width}.png"), full_page=True)


def main() -> int:
    errors: list[str] = []
    report: list[str] = []
    console_errors: list[str] = []
    with sync_playwright() as p:
        browser = p.chromium.launch()
        mctx = browser.new_context(
            viewport={"width": 390, "height": HEIGHT},
            is_mobile=True,
            has_touch=True,
            device_scale_factor=3,
        )
        page = mctx.new_page()
        page.on("pageerror", lambda e: console_errors.append(f"pageerror: {e}"))

        # ── Startseite ─────────────────────────────────────────────────────
        resp = page.goto(BASE + "/", wait_until="networkidle", timeout=60000)
        print(f"Home: URL={page.url} Status={resp.status if resp else '?'} Titel={page.title()!r}")
        if resp is not None and resp.status >= 400:
            errors.append(f"Home HTTP {resp.status}")
        body_text = page.locator("body").inner_text(timeout=10000)
        if len(body_text.strip()) < 20:
            errors.append("Home-Seite rendert fast keinen Text (SSR/API-Problem?)")
        screenshot(page, "home")
        check_page(page, "home", errors, report)

        # ── Report-Formular (Navigation über Link oder direkter Pfad) ──────
        report_urls = []
        for href in page.eval_on_selector_all(
            "a[href]", "els => els.map(e => e.getAttribute('href'))"
        ):
            if not href or href.startswith("#") or href.startswith("javascript:"):
                continue
            if "report" in href.lower() and href not in report_urls:
                report_urls.append(href)
        if not report_urls:
            report_urls = ["/report"]
        target = report_urls[0]
        if target.startswith("/"):
            target = BASE + target
        elif not target.startswith("http"):
            target = BASE + "/" + target
        resp = page.goto(target, wait_until="networkidle", timeout=60000)
        print(f"Report: URL={page.url} Status={resp.status if resp else '?'} Titel={page.title()!r}")
        if resp is not None and resp.status >= 400:
            errors.append(f"Report-Seite HTTP {resp.status} ({target})")
        page.wait_for_timeout(500)
        screenshot(page, "report")
        check_page(page, "report", errors, report)

        # ── Meldungs-Detail, falls auf der Startseite verlinkt ─────────────
        page.goto(BASE + "/", wait_until="networkidle", timeout=60000)
        detail = None
        for href in page.eval_on_selector_all(
            "a[href]", "els => els.map(e => e.getAttribute('href'))"
        ):
            if href and "/requests/" in href:
                detail = href
                break
        if detail:
            if detail.startswith("/"):
                detail = BASE + detail
            elif not detail.startswith("http"):
                detail = BASE + "/" + detail
            resp = page.goto(detail, wait_until="networkidle", timeout=60000)
            print(f"Detail: URL={page.url} Status={resp.status if resp else '?'} Titel={page.title()!r}")
            if resp is not None and resp.status >= 400:
                errors.append(f"Detail-Seite HTTP {resp.status} ({detail})")
            screenshot(page, "detail")
            check_page(page, "detail", errors, report)
        else:
            report.append("[INFO] Keine Meldungs-Detail-Links auf der Startseite gefunden")

        mctx.close()
        browser.close()

    for line in report:
        print(line)
    if console_errors:
        print("Page-Errors:")
        for e in console_errors[:10]:
            print("  -", e)
        errors.append(f"{len(console_errors)} Page-Errors")
    print("─" * 60)
    if errors:
        print(f"❌ UI-Check: {len(errors)} Problem(e)")
        for e in errors:
            print("  -", e)
        return 1
    print(f"✅ UI-Check: 0 Probleme bei {', '.join(str(w) for w in WIDTHS)} px")
    return 0


if __name__ == "__main__":
    sys.exit(main())
