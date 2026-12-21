# DayLog for the web

The DayLog time logger as a website. It follows the same rules as the iOS app (see `../PLAN.md`, milestone M10), keeps
everything in the browser on each device (IndexedDB), works offline, and can be added to the iPhone Home Screen.

Live site (after GitHub Pages is turned on): **https://devajana.github.io/DayLog/**

## Use it on an iPhone

1. Open the link in **Safari**.
2. Tap **Share**, then **Add to Home Screen**, then **Add**.
3. Open DayLog from the Home Screen. It runs full screen and offline.

Each phone keeps its own data. Settings > **Download a backup** saves everything to a file; **Restore from a backup**
loads it on another phone or browser. Clearing Safari's website data deletes the logs, so keep a backup.

Check-ins: while DayLog is open, it asks "Still going?" every 30 minutes (15 to 60 in Settings). A website can't send
notifications while it is closed, so when you come back after a check-in was due, DayLog asks what happened instead of
ending the timer. A check-in that was on screen and left unanswered for another interval ends the session at the
check-in's time, like the iOS app.

## Develop

```bash
cd web
npm install
npm run dev        # http://localhost:5173
npm test           # unit and storage tests (Vitest)
npm run coverage   # with coverage of src/core
npm run build      # type check + production build into dist/
npm run e2e        # browser flows (Playwright) against the build; set CHROME_PATH to use an installed Chrome
```

Layout: `src/core` is the logic (no UI), one file per area like the Swift `DayLogCore`; `src/ui` is the screens
(Preact); `tests/unit` and `tests/e2e` are the tests.

## Hosting

GitHub Pages, free. `.github/workflows/web.yml` tests every change and, on `main`, publishes the build to the
`gh-pages` branch. One-time setup in the repository: **Settings > Pages > Build and deployment > Source: Deploy from a
branch > Branch: `gh-pages`, folder `/ (root)` > Save**.
