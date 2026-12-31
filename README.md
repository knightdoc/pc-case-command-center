# PC Case Command Center

A dark, glanceable command center dashboard for a small HDMI monitor mounted inside a PC case. One HTML file that contains everything it needs; no build step, no framework. Open it fullscreen and it turns the case screen into a live status display.

![PC Case Command Center dashboard](docs/dashboard.png)

## What it shows

- **Clock, date, and weather**: current conditions with a condition icon (clear, rain, thunderstorm, fog, snow, and a moon at night), feels like, high/low, wind, rain chance, and humidity. Weather comes from [Open-Meteo](https://open-meteo.com/), no API key needed.
- **CPU and GPU**: temperature and load, with sparklines of recent load history, plus the detected hardware names.
- **Pi-hole**: percent blocked today, total queries, blocked/allowed counts, active clients, and blocking on/off status.
- **Mini tiles**: RAM and VRAM use, network down/up throughput, fastest fan RPM, SSD temperature, and storage used.

Every panel carries a **LIVE / DEMO / OFFLINE** indicator, so you always know whether a number is real. Anything not connected yet shows gently animated demo values, clearly labeled, never fake data dressed up as live. Temperatures stay muted until they actually matter, then warn amber, then red.

The layout adapts to the screen: normal landscape panels, long strip displays (e.g. 1920×480), and compact screens (e.g. 800×480) all get a layout with no scrolling and big numbers.

## Quick start

1. Open `pc-case-command-center.html` in a browser. Weather and clock work immediately (edit the `CONFIG` block at the top of the file to set your city and coordinates).
2. For CPU/GPU/RAM/fan/SSD data, install [Libre Hardware Monitor](https://github.com/LibreHardwareMonitor/LibreHardwareMonitor), run it as administrator, and enable **Options → Remote Web Server → Run**. The dashboard reads `http://127.0.0.1:8085/data.json` every 2 seconds. Enable **Start Minimized** and **Minimize To Tray** so it stays out of the way.
3. For Pi-hole stats, see the helper setup below.

## Pi-hole setup

Pi-hole v6's API blocks cross origin requests from a local file page, so the dashboard can't read it directly from the browser. The included helper solves this: a tiny PowerShell relay that runs on your PC, asks Pi-hole for the stats, and serves them to the dashboard on `http://127.0.0.1:8086/pihole.json` (localhost only).

1. In Pi-hole's web interface, create an **app password** (Settings → Web interface/API). If another dashboard already uses one, reuse it; regenerating breaks the other one.
2. Edit the `CONFIG` block in your local copy of `pc-case-command-center.html`: set `piholeBaseUrl` to your Pi-hole's address (e.g. `http://pi.hole` or its LAN IP) and `piholeAppPassword` to the app password. **Never commit or share a copy of the file with a real password in it.**
3. Run the helper installer, which tests the login, moves the password into a local helper config, and sets the helper to start at sign in:

   ```powershell
   powershell -ExecutionPolicy Bypass -File .\scripts\Install-PiholeHelper.ps1
   ```

The dashboard tries the helper first and falls back to the direct API if a password is configured.

## Auto launch on boot (Windows)

The scripts in `scripts/` set everything up as sign in scheduled tasks:

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\Install-Autostart.ps1 -StartNow
```

This installs the dashboard to `%LOCALAPPDATA%\PCCommandCenter` and creates three tasks:

- **PC Command Center**: launches the dashboard fullscreen in Edge kiosk mode on the smallest monitor that is not the primary (your case screen), 10 seconds after sign in. Use `-MonitorIndex` on `Start-CommandCenter.ps1` to override the choice.
- **PC Command Center - Libre Hardware Monitor**: starts Libre Hardware Monitor with highest privileges so all sensors are readable without a UAC prompt every boot.
- **PC Command Center - Pi-hole Helper**: starts the Pi-hole relay (created by `Install-PiholeHelper.ps1`).

The dashboard appears after you sign in, not before, because Windows has no desktop to draw on until then. To remove the tasks, run `scripts\Uninstall-Autostart.ps1`.

## Configuration

All settings live in the `CONFIG` block near the top of `pc-case-command-center.html`:

| Setting | Purpose |
|---|---|
| `city`, `latitude`, `longitude` | Weather location |
| `hardwareUrl` | Libre Hardware Monitor endpoint (default `http://127.0.0.1:8085/data.json`) |
| `piholeHelperUrl` | Local Pi-hole helper endpoint |
| `piholeBaseUrl`, `piholeAppPassword` | Direct Pi-hole API fallback (keep the password out of git) |

## Troubleshooting

- **Hardware tiles stuck on DEMO**: Libre Hardware Monitor isn't running or its Remote Web Server is off. Check `http://127.0.0.1:8085/data.json` in a browser. Note that `winget install LibreHardwareMonitor.LibreHardwareMonitor` may not create a Start menu entry; launch the exe from the WinGet packages folder as administrator the first time.
- **Pi-hole tile stuck on DEMO**: the helper isn't running. Check the **PC Command Center - Pi-hole Helper** task state and `http://127.0.0.1:8086/pihole.json`; the helper log is at `%LOCALAPPDATA%\PCCommandCenter\pihole-helper.log`.
- **SSD temperature looks impossibly hot**: drives report several sensors plus warning/critical thresholds. The dashboard prefers the composite drive temperature and ignores threshold sensors; if your drive names things differently, check what Libre Hardware Monitor reports under the drive's Temperatures group.
- **Dashboard opens on the wrong monitor**: the launcher picks the smallest display that is not the primary. Pass `-MonitorIndex` to `Start-CommandCenter.ps1` to force a specific one; the launcher log at `%LOCALAPPDATA%\PCCommandCenter\launcher.log` lists what it detected.

## License

Apache-2.0. See [LICENSE](LICENSE).
