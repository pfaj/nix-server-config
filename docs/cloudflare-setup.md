# Cloudflare Tunnel Setup — `monoserver`

> Last updated: 2026-12-13
> Host: `monoserver-desktop-nixos` (`10.0.0.167` / `10.0.0.37`, Tailscale `100.111.83.106`)
> Domain: `ajimenez.me`

This document describes the Cloudflare Tunnel that fronts Caddy on the NixOS server. Caddy remains the **single application entrypoint**; the tunnel only forwards public hostnames to Caddy over localhost.

---

## 1. Summary

| Item | Value |
|---|---|
| Tunnel name | `monoserver` |
| Tunnel ID | `dc7e294b-6324-4e10-96cd-bf8ba9fff71d` |
| Management mode | **Locally-managed** (ingress lives in NixOS config, not the dashboard) |
| Cloudflare account ID | `c98378e5746c90d029ffe884bfba8170` |
| Cloudflare zone ID (`ajimenez.me`) | `1c83bb69b6444494e48326d517eda818` |
| `cloudflared` version | `2026.11.1` |
| systemd unit | `cloudflared-tunnel-dc7e294b-6324-4e10-96cd-bf8ba9fff71d.service` |
| Credentials file | `/var/lib/cloudflared/dc7e294b-6324-4e10-96cd-bf8ba9fff71d.json` (`root:root 0600`) |
| Transport | `auto` → currently **QUIC**, IPv4 edge IPs |
| Status | `enabled`, `active`, tunnel **healthy**, 4 edge connections |
| Public hostnames | `search.ajimenez.me`, `foto.ajimenez.me` |

---

## 2. Architecture

```
Internet
   │  DNS: search/foto.ajimenez.me
   ▼
Cloudflare edge (proxied, TLS terminated at edge)
   │  Cloudflare Tunnel (QUIC, outbound only from server)
   ▼
cloudflared  ──►  https://localhost:443  (Caddy)
                        │  SNI = <hostname>, noTLSVerify
                        ▼
                  Caddy vhost routing
                    ├─ search.ajimenez.me → http://localhost:8888  (SearXNG)
                    └─ foto.ajimenez.me   → http://localhost:2283  (Immich)
```

Key property: **no inbound ports are forwarded on the router** for HTTP/S. `cloudflared` makes outbound QUIC (UDP 7844) connections to Cloudflare and receives requests over that tunnel.

---

## 3. Request flow

1. A client resolves `search.ajimenez.me` / `foto.ajimenez.me` to Cloudflare anycast IPs (proxied CNAME).
2. Cloudflare terminates client TLS and forwards the request through the tunnel.
3. `cloudflared` on the server receives it and connects to `https://localhost:443`, setting:
   - `originServerName` = the hostname (so Caddy picks the right vhost via SNI)
   - `noTLSVerify = true` (origin is localhost; avoids depending on a CA bundle)
4. Caddy serves the matching vhost and reverse-proxies to the app on localhost.
5. Unknown hostnames fall through to `http_status:404`.

---

## 4. NixOS configuration

### Files

| File | Purpose |
|---|---|
| `/home/monoserver/.config/nixos/modules/nixos/cloudflared.nix` | Tunnel definition + ingress |
| `/home/monoserver/.config/nixos/modules/nixos/default.nix` | Exposes `cloudflared` module |
| `/home/monoserver/.config/nixos/hosts/monoserver/desktop/configuration.nix` | Imports the module |
| `/var/lib/cloudflared/<tunnel-id>.json` | Tunnel credentials (outside Nix store) |

### Module contents (`cloudflared.nix`)

```nix
{ ... }:
{
  services.cloudflared = {
    enable = true;
    tunnels."dc7e294b-6324-4e10-96cd-bf8ba9fff71d" = {
      credentialsFile = "/var/lib/cloudflared/dc7e294b-6324-4e10-96cd-bf8ba9fff71d.json";
      default = "http_status:404";
      ingress = {
        "search.ajimenez.me" = {
          service = "https://localhost:443";
          originRequest = {
            originServerName = "search.ajimenez.me";
            noTLSVerify = true;
          };
        };
        "foto.ajimenez.me" = {
          service = "https://localhost:443";
          originRequest = {
            originServerName = "foto.ajimenez.me";
            noTLSVerify = true;
          };
        };
      };
    };
  };
}
```

### How the module runs it

- Generates `/nix/store/<hash>-cloudflared.yml` with the ingress rules.
- Runs as a **dynamic user** (`DynamicUser = true`), with the credentials passed via systemd `LoadCredential` (so the service user never reads the root-only file directly).
- `Restart = on-failure`; starts on boot (`wantedBy = multi-user.target`).
- Effective command:
  `cloudflared tunnel --config=<generated>.yml --no-autoupdate run`

### Rebuild

```bash
cd /home/monoserver/.config/nixos
sudo nixos-rebuild switch --flake .#monoserver/desktop
```

Validate without activating:

```bash
sudo nixos-rebuild dry-build --flake .#monoserver/desktop
```

---

## 5. DNS records

| Name | Type | Target | Proxied | Notes |
|---|---|---|---|---|
| `search.ajimenez.me` | CNAME | `dc7e294b-6324-4e10-96cd-bf8ba9fff71d.cfargotunnel.com` | yes | SearXNG via tunnel |
| `foto.ajimenez.me` | CNAME | `dc7e294b-6324-4e10-96cd-bf8ba9fff71d.cfargotunnel.com` | yes | Immich via tunnel |
| `ajimenez.me` | A | `185.199.108–111.153` | yes | GitHub Pages (not this server) |
| `ajimenez.me` | MX | `eforward{1..5}.registrar-servers.com` | no | Email |
| `vault.ajimenez.me` | A | `73.46.137.109` | yes | **Stale** — no active vhost; remove or repoint if Vaultwarden returns |

The old A records for `search`/`foto` (pointing at the origin IP) were replaced by the CNAMEs above.

---

## 6. TLS / ACME

Caddy serves `search`/`foto` using an explicit certificate:

- Cert: `/var/lib/acme/ajimenez.me/cert.pem` → `fullchain.pem`
- Key: `/var/lib/acme/ajimenez.me/key.pem`
- Group: `caddy`
- Subject: `CN=*.ajimenez.me` (covers `ajimenez.me` and all first-level subdomains)
- Issuer: Let's Encrypt
- **Expires: 2027-01-13 14:46:42 UTC** (09:46 EST)

### ACME configuration

`/home/monoserver/.config/nixos/modules/nixos/acme.nix`:

```nix
security.acme.certs."ajimenez.me" = {
  domain = "ajimenez.me";
  extraDomainNames = [ "*.ajimenez.me" ];
  dnsProvider = "cloudflare";              # DNS-01 (required for wildcard)
  dnsResolver = "1.1.1.1:53";
  environmentFile = "/home/monoserver/.config/env/reverseproxy.env";
  dnsAuthoritativePropagationCheck = false;
  dnsRecursivePropagationCheck = false;
};
```

- Token variable: `CLOUDFLARE_DNS_API_TOKEN` in `/home/monoserver/.config/env/reverseproxy.env` (mode `0600`)
- Because DNS-01 is used, **renewal does not require inbound port 80**.
- Renewal timer: `acme-renew-ajimenez.me.timer`, daily at **02:47 America/New_York**
- `lego` renews when ≤ 30 days remain.

Renewal schedule as of 2026-12-13:
| Run | Result |
|---|---|
| Mon 2026-12-14 02:47 EST | skip (window opens ~09:46 EST) |
| **Tue 2026-12-15 02:47 EST** | **actual renewal** |

> The token previously had an IP allowlist that rejected the server's egress IPs (`9109: Cannot use the access token from location…`). The filter has been removed/updated; as of 2026-12-13 the token works over **both IPv4 and IPv6**, and a real TXT create/delete test succeeded on both.

---

## 7. Exposure / firewall

- Router: **no forwards** for `22`, `80`, or `443` (SSH forward removed earlier; HTTP/S forwards not present).
- External checks confirm `73.46.137.109:80/443` time out — the tunnel is the only public path.
- Caddy still binds `0.0.0.0:80` and `0.0.0.0:443` for **LAN** access and for `cloudflared` via `localhost:443`.
- Other LAN-only listeners (not publicly forwarded):
  - `9090` Cockpit
  - `2283` Immich
  - `8096` Jellyfin
  - `8888` SearXNG
  - `25565` Minecraft
  - `5006` Actual Budget (`actual.local`)
  - `2019` Caddy admin (localhost)
  - `5432` Postgres (localhost)
- Tunnel egress: QUIC/UDP 7844 to Cloudflare edge; `auto` falls back to HTTP/2 if UDP is blocked.

---

## 8. Operations

### Status

```bash
sudo systemctl status cloudflared-tunnel-dc7e294b-6324-4e10-96cd-bf8ba9fff71d.service
sudo journalctl -u cloudflared-tunnel-dc7e294b-6324-4e10-96cd-bf8ba9fff71d.service -f
```

Look for `Registered tunnel connection` and `location=miaXX`.

### Restart

```bash
sudo systemctl restart cloudflared-tunnel-dc7e294b-6324-4e10-96cd-bf8ba9fff71d.service
```

### Verify public endpoints

```bash
curl -sS -o /dev/null -w '%{http_code}\n' https://search.ajimenez.me/
curl -sS -o /dev/null -w '%{http_code}\n' https://foto.ajimenez.me/
```

Expected: `200`.

### Add a new public hostname

1. Add a Caddy vhost in `modules/nixos/caddy.nix` if the app isn't already served.
2. Add an ingress entry in `modules/nixos/cloudflared.nix`:

   ```nix
   "app.ajimenez.me" = {
     service = "https://localhost:443";
     originRequest = {
       originServerName = "app.ajimenez.me";
       noTLSVerify = true;
     };
   };
   ```

3. Create a **proxied CNAME** in Cloudflare:

   ```
   app.ajimenez.me  →  dc7e294b-6324-4e10-96cd-bf8ba9fff71d.cfargotunnel.com
   ```

4. Rebuild:

   ```bash
   cd /home/monoserver/.config/nixos
   sudo nixos-rebuild switch --flake .#monoserver/desktop
   ```

5. Test with `curl`.

> Because the tunnel is **locally-managed**, do **not** add public hostnames under Zero Trust → Networks → Tunnels. Ingress is defined only in Nix.

### Back up the credentials

```bash
sudo cat /var/lib/cloudflared/dc7e294b-6324-4e10-96cd-bf8ba9fff71d.json
```

Store it securely (password manager / encrypted backup). It is **not** in the Nix store or git. If lost, the tunnel must be recreated.

### Recreate the tunnel (if credentials are lost)

1. Create a new tunnel in Cloudflare (dashboard or API) with `config_src: local`.
2. Save its credentials JSON to `/var/lib/cloudflared/<new-id>.json`, `root:root 0600`.
3. Update the tunnel ID and `credentialsFile` in `modules/nixos/cloudflared.nix`.
4. Rebuild.
5. Update the `search`/`foto` CNAMEs to `<new-id>.cfargotunnel.com`.

### Rollback

```bash
sudo nixos-rebuild switch --rollback
```

A patch of the pre-tunnel working tree was saved to:

```
/home/monoserver/nixos-pre-tunnel-20261213-184807.patch
```

To fully remove the tunnel, delete `modules/nixos/cloudflared.nix`, remove the `cloudflared` entries from `modules/nixos/default.nix` and the host import list, rebuild, and point DNS back to the origin A record if desired.

---

## 9. Security notes

- Tunnel credentials are `root:root 0600`; the service uses `DynamicUser` + `LoadCredential`.
- The **temporary setup API token was deleted** from `/var/lib/cloudflared/cf-api-token` after setup. If it still exists in the Cloudflare dashboard, delete it there too.
- The ACME DNS token is zone-scoped to `ajimenez.me` with DNS edit rights and **no IP filter** now. Consider periodic rotation.
- `reverseproxy.env` is mode `0600`.
- `noTLSVerify` is safe here because the origin is `localhost:443`; SNI is still set so Caddy routes correctly.
- Keep router forwards for `80`/`443`/`22` closed; Cloudflare is the only ingress.

---

## 10. Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| Cloudflare **1033** | Tunnel not connected | `systemctl status`/`journalctl` the unit; restart |
| **502/521/522** | Caddy or app down, wrong port | Check `systemctl status caddy` and the app unit |
| **404** from tunnel | Hostname missing from ingress | Add entry in `cloudflared.nix`, rebuild |
| TLS error to origin | Wrong SNI / Caddy vhost | Ensure `originServerName` matches the hostname |
| ACME `9109` | Token IP filter rejects egress | Remove/update the token's IP allowlist |
| ACME renewal skipped | Still inside 30-day window | `lego` log: `Skip renewal: … renewal can be performed in …` |
| DNS not updating | Record not proxied / wrong target | Must be proxied CNAME → `<tunnel-id>.cfargotunnel.com` |

Useful checks:

```bash
# tunnel connection state
sudo journalctl -u cloudflared-tunnel-dc7e294b-6324-4e10-96cd-bf8ba9fff71d.service -n 30

# ACME decision
sudo journalctl -u acme-order-renew-ajimenez.me.service -n 30 --no-pager

# cert expiry
sudo openssl x509 -enddate -noout -in /var/lib/acme/ajimenez.me/cert.pem
```

---

## 11. Change log

- **2026-12-13**
  - Created locally-managed tunnel `monoserver` (`dc7e294b-…`) with 4 QUIC edge connections.
  - Wrote credentials to `/var/lib/cloudflared/dc7e294b-….json` (`root:root 0600`).
  - Added `modules/nixos/cloudflared.nix`, wired into `default.nix` and the host imports.
  - `nixos-rebuild switch` activated the tunnel service.
  - Switched `search.ajimenez.me` and `foto.ajimenez.me` from origin A records to proxied tunnel CNAMEs.
  - Verified public `200` responses through Cloudflare; confirmed direct origin `80/443` unreachable externally.
  - Removed the temporary setup API token from the server.
  - Fixed the ACME DNS token's IP allowlist; verified DNS-01 TXT create/delete over IPv4 and IPv6.
  - `chmod 600` on `/home/monoserver/.config/env/reverseproxy.env`.
