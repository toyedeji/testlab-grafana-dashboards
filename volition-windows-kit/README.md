# Volition Dashboards: Windows kit (spreadsheet to Grafana, all local)

One command turns a client's spreadsheet into an interactive Grafana dashboard **on the client's own Windows machine**. The data never leaves that machine.

## What it does

1. Installs **Grafana** (free, open source) as a Windows service that starts with the computer.
2. Reads the client's **Excel (.xlsx) or CSV** file, without Excel needing to be installed:
   - finds the right tab and the header row
   - skips title rows, blank rows and TOTAL rows
   - understands mixed date styles, `$1,234.50`, `(25.00)` negatives and blanks
3. Loads it into a private **local database** (a single SQLite file) that Grafana opens read-only.
4. Builds a dashboard automatically from the columns it finds:
   - **Headline numbers** for each amount column, with % change against the previous period.
   - **Pickers:** *Break down by*, *Compare with*, *Measure* and *Group dates by* (day/week/month).
   - **Filters** for every category column.
   - **Charts:** trend over time, share donut, ranking table (click a name to filter the dashboard to it), a two-way breakdown table, day-of-week pattern and mix over time.
   - **Raw data view:** the latest matching rows.
5. **Refreshes** from the spreadsheet every hour (a scheduled task), so edits to the file show up automatically.
6. Locks things down:
   - Grafana can be reached only from the local network and the client's Tailscale network.
   - Sign-up and anonymous access are off, and Grafana's usage reporting is turned off.
   - The data folder is restricted to administrators.
7. Writes an **installation record** (`C:\VolitionDashboards\INSTALLATION-RECORD.txt`) for the client.

## Run it (on the client's machine, PowerShell as Administrator)

```powershell
Set-ExecutionPolicy -Scope Process Bypass -Force
iwr https://github.com/toyedeji/testlab-grafana-dashboards/archive/refs/heads/volition-sales-demo.zip -OutFile $env:TEMP\kit.zip
Expand-Archive $env:TEMP\kit.zip $env:TEMP\kit -Force
cd "$env:TEMP\kit\testlab-grafana-dashboards-volition-sales-demo\volition-windows-kit"
.\Install-VolitionDashboards.ps1 -Spreadsheet "C:\path\to\the\file.xlsx"
```

It takes about 5–10 minutes. At the end it prints the dashboard address and where the admin password is saved.

Useful options:

| Option | What it does |
|---|---|
| `-Sheet "Sales"` | Use a specific tab (default: the biggest one) |
| `-Title "Acme Sales"` | Dashboard title |
| `-RefreshMinutes 15` | How often to re-read the spreadsheet (default 60) |
| `-TailscaleHttps` | Also publish `https://<machine>.<tailnet>.ts.net`, visible only on the client's Tailscale network |
| `-Port 3000` | Grafana's port |

**No internet on the client machine?** On any machine with internet, run `.\Install-VolitionDashboards.ps1 -DownloadOnly -OfflineFolder D:\volition-offline`. Copy that folder over (for example with Tailscale's file sending or Remote Desktop copy and paste). Then run the installer from the copied `kit` folder with `-OfflineFolder` pointing at the copy.

## After install

- **Change the spreadsheet:**

  ```powershell
  C:\VolitionDashboards\kit\Update-DashboardData.ps1 -Spreadsheet "C:\new\file.xlsx"
  ```

- **Fix a column the kit guessed wrong:** edit `C:\VolitionDashboards\config.json` and add, for example:

  ```json
  "overrides": { "Notes": "detail", "Zip": "dimension" }
  ```

  The kinds are `dimension` (a category to filter by), `measure` (an amount to add up), `detail` (shown only in the raw rows) and `ignore`. Then run `Update-DashboardData.ps1`.
- **Remove everything:** `C:\VolitionDashboards\kit\Uninstall-VolitionDashboards.ps1`. It never touches the original spreadsheet, and it won't remove a Grafana that this kit didn't install.

## Safety notes

- If Grafana is already installed and wasn't installed by this kit, the installer stops rather than change it.
- Downloads come from grafana.com and sqlite.org over HTTPS. The Grafana installer's checksum is verified against Grafana's published value.
- The Grafana admin password is generated randomly and saved to `C:\VolitionDashboards\ADMIN-PASSWORD.txt` (administrators only). Change it after first login and delete that file.

## Files

| File | What it is |
|---|---|
| `Install-VolitionDashboards.ps1` | One-command install |
| `Update-DashboardData.ps1` | Reads the spreadsheet into the local database (also run by the scheduled task) |
| `Build-Dashboard.ps1` | Builds the dashboard from the detected columns |
| `Uninstall-VolitionDashboards.ps1` | Removes everything |
| `lib/Common.ps1` | Spreadsheet reading and shared helpers |
| `sample/Harbor-Pine-Sales-Log.xlsx` | Sample spreadsheet (fictional data) for demos and testing |

Works with the PowerShell built into Windows 10/11 and Windows Server 2016 or later.
