# Maya work — branch notes

Repo: Umyerrbhatti/tablevue · Branch: workspace/maya-host-scan-seat · NOT main, NOT the database branch.

This content is on branch `workspace/maya-host-scan-seat` (created from `origin/main`). To review locally:

```bash
git fetch origin workspace/maya-host-scan-seat
git switch workspace/maya-host-scan-seat
```

Contents
- maya/portal-v4/ — portal v4 build (index.html, tablevue-core.js 1.4.0, qrcode.js), tests, PRODUCTION-NOTES.md
- maya/host-patches/ — patched iPad/guest/booking pages + body patches against live artifacts, test scripts
- maya/host-scan-seat/ — iPad scan→arrive→seat build (ipad-host.body.html, body sha256 07faccd7b3e2…), patches, test-seat-flow.js, screenshots

Nothing here is deployed. The HostAPI calls in host-scan-seat are stubs pending the Architect's RPCs.
