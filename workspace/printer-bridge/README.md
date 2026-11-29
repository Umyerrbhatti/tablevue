# TableVue print bridge

Sends check receipts from the host iPad app to Epson thermal printers by IP address.

```
iPad (host app)  --HTTP, LAN, token-->  Print bridge (mini PC on restaurant LAN)  --TCP 9100 (ESC/POS)-->  Epson TM printer
```

Why a bridge: printers speak raw ESC/POS over TCP port 9100 and cannot be reached from a browser. The bridge also serves the host app, so the iPad talks to one address on the same origin, with no CORS or mixed-content problems.

## 1. Hardware
- **Printer models:** any Epson ESC/POS model with Ethernet (for example TM-T20III/T20X, TM-T88VI/VII, TM-m30II/m30III, TM-T82). USB-only or Bluetooth-only models won't work with this bridge.
- **Paper:** 80 mm (48 characters per line) is the default. 58 mm (32 characters) is supported.
- **Bridge host:** any always-on mini PC or Raspberry Pi on the same LAN as the printers, with Node.js 18 or later.

## 2. Printer network setup (one time per printer)
1. Connect the printer to Ethernet. Print the network status sheet (hold FEED while powering on, or per the model manual) and note its IP address.
2. **Reserve the IP in the router (DHCP reservation)** so it never changes. A printer that changes IP stops printing without warning.
3. Confirm TCP port 9100 is open from the bridge host: `nc -vz 192.168.10.50 9100`.
4. Keep printers on the restaurant LAN. Don't expose port 9100 to the internet or to guest Wi-Fi.

## 3. Install the bridge
```bash
sudo useradd --system --home /opt/tablevue-print-bridge tablevue
sudo mkdir -p /opt/tablevue-print-bridge && sudo cp -r . /opt/tablevue-print-bridge/
cd /opt/tablevue-print-bridge
sudo cp config.example.json config.json
sudo chown -R tablevue /opt/tablevue-print-bridge
```
Create the token (at least 16 characters) and keep it out of the config file:
```bash
sudo sh -c 'echo "TV_PRINT_TOKEN=$(openssl rand -hex 24)" > /etc/tablevue-print-bridge.env'
sudo chmod 600 /etc/tablevue-print-bridge.env
```
Run as a service:
```bash
sudo cp tablevue-print-bridge.service /etc/systemd/system/
sudo systemctl daemon-reload && sudo systemctl enable --now tablevue-print-bridge
```
Check it: `curl http://localhost:8080/api/health`

## 4. Add a printer (two ways)
- **In the app:** Printers → Add printer by IP address → name, IP, port 9100, paper width → Add printer → Check status → Test print.
- **In config.json:** add an entry to `printers`, then restart the service.

Printer entry fields: `id`, `name`, `ip` (must be a private LAN address), `port` (9100), `paper` (80 or 58), `cut` (auto-cut), `drawer` (open cash drawer on each print).

## 5. Open the host app
Open `http://<bridge-ip>:8080/` on the iPad (or `http://host-stand.local:8080/` if mDNS works). Enter the token in Printers → Print bridge → Connect. The token is kept for that browser tab session only.

## 6. Daily use
- Check → Print check → choose printer → **Print on thermal printer**. The receipt includes guest, party, table, server, total and the manager note.
- The job queue retries three times per print. Failed prints show a toast with the reason.
- If the bridge is unreachable, the app falls back to browser print.

## 7. Troubleshooting
| Symptom | Likely cause | Fix |
|---|---|---|
| Printers shows "bridge not reachable" | Wrong address, or service down | `systemctl status tablevue-print-bridge`; open the bridge address |
| "Bad or missing token" | Token typed wrong | Re-enter token; check `/etc/tablevue-print-bridge.env` |
| Status "Offline" | Printer off, cable, or IP changed | Print the network sheet; check the DHCP reservation |
| "Online · OUT OF PAPER" | Paper sensor | Load paper, then Test print |
| Prints garbage characters | Wrong code page or non-Latin text | See section 8 |
| Receipt cut off at the bottom | Feed too short | Increase feed in `escpos.js` `cut()` |
| Print works but no cut | Model has no auto-cutter | Set `"cut": false` |

## 8. Known limits (decide before go-live)
- **Arabic text:** the builder is ASCII-only. Non-Latin names print as `?`. Options: (a) print the Latin-script name field only, (b) enable an Arabic code page on the printer and extend `escpos.js` to encode with it (code page number depends on the model; confirm in its manual), (c) transliterate.
- **Items and prices:** the current check shows the total only. POS line items will be added when the POS connection exists.
- **Cash drawer:** the kick pulse is `ESC p 0 25 250`, the common pin-2 setting. Some drawers need pin 5; check the drawer cable.
- **Status codes:** `DLE EOT` real-time status is implemented for online and paper sensor. Confirm the bit meanings for your model.
- **Storage:** job history is in memory and resets on restart. Printed receipts are not stored by the bridge.

## 9. Security
- The bridge only talks to private LAN addresses (10/8, 172.16/12, 192.168/16). Public IPs are rejected.
- Every API call needs the bearer token, compared in constant time.
- Keep the bridge on the restaurant network. For remote access, use a VPN, not a port forward.
- Put HTTPS in front (Caddy or nginx with the restaurant's internal certificate) if the iPad is in a browser that requires it. Plain HTTP on a private LAN works for this setup.
- Receipts contain guest names and manager notes, which are personal data under PDPL. Keep them off shared printers in public areas and do not log receipt bodies.

## 10. Tests
```bash
npm test
```
- `test/api-test.js` checks the API: auth, validation, status, printing, cut command, retries, and the 58/80 mm column width.
- `test/e2e-ui.js` runs the iPad app in Chromium against the bridge and a simulated Epson, and checks that the receipt bytes arrive.
- Before go-live, run `npm test`, then one Test print and one Print check on each physical printer.

## API
| Method | Path | Auth | Purpose |
|---|---|---|---|
| GET | /api/health | no | liveness and printer count |
| GET | /api/printers | yes | list printers |
| POST | /api/printers | yes | add printer `{name, ip, port, paper, cut, drawer}` |
| DELETE | /api/printers/:id | yes | remove printer |
| GET | /api/printers/:id/status | yes | online and paper status |
| POST | /api/printers/:id/test | yes | test print (202, returns job) |
| POST | /api/printers/:id/check | yes | print check (202, returns job) |
| GET | /api/jobs/:id | yes | job status: queued, printing, done, failed |
| GET | /api/jobs | yes | recent jobs |

## 11. Production design: outbound-only print agent (decided)
Production uses `agent.js`, not the inbound server. The agent makes only outbound HTTPS calls to the cloud project.
- The cloud queues print jobs in `print_jobs` (migration 0004). The agent claims pending jobs for its site with an atomic update, sends ESC/POS to the local printer on TCP 9100, then marks the job `done` or `failed` with the reason.
- The agent sends a heartbeat to `agent_heartbeats` every 30 s. Missing heartbeats page the on-call engineer (DevOps runbook).
- No inbound ports are opened on the restaurant network. Printers, the agent and the iPads sit on the staff VLAN. The agent needs only TCP 9100 to the printers and HTTPS to the cloud.
- Set the agent's key per site in `TV_AGENT_KEY` (never in the config file). Rotate it quarterly.
- Start: `TV_AGENT_CONFIG=agent.config.json node agent.js`. Copy `agent.config.example.json` and set `cloudUrl`, `siteId` and the printers.
- `test/agent-test.js` runs the agent against a mock cloud and the simulated Epson (7 checks).
- Still to build with the cloud project: the iPad path that inserts print jobs into the cloud, and the agent role and its row policies.
