# openwrt-leaktest

IP, DNS and WebRTC leak tests for OpenWrt 25.12+, in LuCI under
**Network > Leak test**, like [ipleak.net](https://ipleak.net) but built into
the router.

- **Test this browser** checks the device that opened the page:
  - its public IPv4 and IPv6 addresses (what every website sees);
  - the DNS resolvers its lookups reach;
  - the addresses WebRTC gives to any page.
- **Test the router** checks the router's own public addresses and the
  resolvers its own lookups reach. That matters when clients look clean but
  the router's resolver (dnsmasq, AdGuard Home, Unbound) forwards outside
  the VPN.

Each address is shown with its network (AS number, ISP) and location, and
marked as the exit network, another network, not public, or **your ISP's**.
List your ISP's AS numbers in the settings so leaks can be told apart from a
DNS provider you chose. To find yours, run a test with the VPN off.

The same router test runs from a shell:

```sh
leaktest            # readable report; exits 1 on a leak
leaktest --json     # as JSON
leaktest info 9.9.9.9
```

## Install

```sh
wget -O /etc/apk/keys/leaktest.pem https://mateusrdp.github.io/openwrt-leaktest/leaktest.pem
echo 'https://mateusrdp.github.io/openwrt-leaktest/packages.adb' > /etc/apk/repositories.d/leaktest.list
apk update && apk add luci-app-leaktest
```

## Privacy

Tests run only when you press a button or run `leaktest`. They contact:

| Service | What for | Sees |
|---|---|---|
| ipleak.net | DNS resolver detection; network and location of each address | the addresses tested, the resolvers |
| api4/api6.ipify.org | the browser's public addresses | the browser's addresses |
| STUN servers (default Google, Cloudflare; editable) | WebRTC addresses | the browser's address |

## How the DNS test works

The tester looks up 20 never-used names of one random session under
ipleak.net. Whichever resolvers do the recursion reach ipleak.net's
authoritative servers, which record them for the session. After a short
pause for late upstream queries, the router asks ipleak.net which resolvers
it saw. It connects to ipleak.net by its own name (`curl --connect-to`), so
collecting adds no lookup of its own.

## Development

See [CLAUDE.md](CLAUDE.md): layout, checks, and the release flow (the owner
runs the release workflow on `main` and picks major, minor or patch).
