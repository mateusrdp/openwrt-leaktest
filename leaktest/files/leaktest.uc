'use strict';

// leaktest - IP and DNS leak tests, shared by /usr/bin/leaktest and the
// rpcd plugin behind LuCI > Network > Leak test.
//
// DNS detection uses ipleak.net's API: every lookup of
// <session>-<label>.ipleak.net reaches ipleak.net's authoritative servers
// from whichever resolver did the recursion, and
// https://<session>-<label>.ipleak.net/dnsdetection/ answers with every
// resolver address seen for that session so far.
//
// All network access goes through curl (no HTTP client in ucode). Every
// value put on a curl command line is validated or generated here, never
// taken verbatim from a caller.

import { open, popen, readfile, mkdtemp, unlink, rmdir } from 'fs';

const API = 'ipleak.net';
const SESSION_RE = /^[a-z0-9]{40}$/;
const ALPHABET = 'abcdefghijklmnopqrstuvwxyz0123456789';

// 20 lookups per session: enough for a forwarder that spreads queries over
// several upstreams to show all of them, few enough to stay quick.
export const DNS_LOOKUPS = 20;

// A lookup completes with the first upstream's answer; the others may still
// be querying ipleak.net's servers. Collecting after this pause includes them.
export const DNS_SETTLE_MS = 2000;

// Per request. Kept short so a whole router test fits in LuCI's RPC timeout.
const CURL_TIMEOUT = 5;

function curl(args) {
	const p = popen(`curl -sS --max-time ${CURL_TIMEOUT} ${args} 2>/dev/null`, 'r');
	if (!p)
		return null;
	const out = p.read('all');
	p.close();
	return out;
}

function parse(text) {
	try { return json(text); } catch (e) { return null; }
}

export function random_label(n) {
	const f = open('/dev/urandom', 'r');
	const bytes = f.read(n);
	f.close();
	let s = '';
	for (let i = 0; i < n; i++)
		s += substr(ALPHABET, ord(bytes, i) % length(ALPHABET), 1);
	return s;
}

export function new_session() {
	return random_label(40);
}

export function valid_session(s) {
	return type(s) == 'string' && match(s, SESSION_RE) != null;
}

export function valid_ip(s) {
	return type(s) == 'string' && length(s) <= 45 && iptoarr(s) != null;
}

// Addresses no website can see: private, loopback, link-local, CGNAT, ULA.
export function is_public(ip) {
	const a = iptoarr(ip);
	if (!a)
		return false;
	if (length(a) == 4)
		return !(a[0] == 10 || a[0] == 127 || a[0] == 0
			|| (a[0] == 172 && a[1] >= 16 && a[1] <= 31)
			|| (a[0] == 192 && a[1] == 168)
			|| (a[0] == 169 && a[1] == 254)
			|| (a[0] == 100 && a[1] >= 64 && a[1] <= 127));
	let unspecified_or_loopback = a[15] <= 1;           // :: and ::1
	for (let i = 0; i < 15; i++)
		if (a[i] != 0)
			unspecified_or_loopback = false;
	return !(unspecified_or_loopback
		|| (a[0] & 0xfe) == 0xfc                          // fc00::/7
		|| (a[0] == 0xfe && (a[1] & 0xc0) == 0x80));      // fe80::/10
}

// "AS1234", "as1234" or "1234" -> 1234; anything else -> null.
export function parse_asn(v) {
	const m = match(`${v}`, /^(AS|as)?([0-9]{1,10})$/);
	return m ? int(m[2]) : null;
}

function dns_host(session) {
	return `${session}-${random_label(20)}.${API}`;
}

// Resolves `count` fresh names of the session through this router's own
// resolver path (curl uses the system resolver). The HTTP answers don't
// matter: only the lookups do.
export function dns_lookups(session, count) {
	if (!valid_session(session))
		return { error: 'invalid session' };
	let args = '';
	for (let i = 0; i < count; i++)
		args += ` -o /dev/null https://${dns_host(session)}/dnsdetection/`;
	curl(`-Z --parallel-max ${count}${args}`);
	return {};
}

// The resolvers ipleak.net saw for the session. --connect-to makes curl
// resolve ipleak.net itself instead of the session name, so collecting adds
// no lookup of its own: the result shows only the lookups being tested
// (the browser's, when the page calls this).
export function dns_collect(session, settle_ms) {
	if (!valid_session(session))
		return { error: 'invalid session' };
	if (settle_ms > 0)
		sleep(settle_ms);
	const host = dns_host(session);
	const data = parse(curl(`--connect-to ${host}:443:${API}:443 https://${host}/dnsdetection/`));
	if (type(data?.ip) != 'object')
		return { error: `no answer from ${API}` };
	return { ips: filter(keys(data.ip), valid_ip) };
}

function normalise(j) {
	if (type(j) != 'object' || !valid_ip(j.ip))
		return null;
	return {
		ip: j.ip,
		asn: parse_asn(j.as_number),
		isp: j.isp_name ?? null,
		country: j.country_name ?? null,
		country_code: j.country_code ?? null,
		city: j.city_name ?? null
	};
}

// Fetches several URLs in one parallel curl run; returns the parsed bodies
// in order (null where a request failed).
function fetch_all(urls) {
	const dir = mkdtemp('/tmp/leaktest.XXXXXX');
	if (!dir)
		return map(urls, () => null);
	let args = '';
	for (let i, u in urls)
		args += ` -o ${dir}/${i} ${u}`;
	curl(`-Z${args}`);
	const out = [];
	for (let i, u in urls) {
		push(out, parse(readfile(`${dir}/${i}`)));
		unlink(`${dir}/${i}`);
	}
	rmdir(dir);
	return out;
}

// Network and location of each address: { ip: info }.
export function ip_info(ips) {
	ips = uniq(filter(ips, (ip) => valid_ip(ip) && is_public(ip)));
	const res = {};
	if (!length(ips))
		return res;
	const bodies = fetch_all(map(ips, (ip) => `https://${API}/json/${ip}`));
	for (let i, ip in ips)
		res[ip] = normalise(bodies[i]) ?? { ip, asn: null, isp: null, country: null, country_code: null, city: null };
	return res;
}

// The router's own public addresses, IPv4 and IPv6, with their info. The
// family is forced by the host name (A-only / AAAA-only).
export function router_ips() {
	return filter(map(fetch_all([ `https://ipv4.${API}/json/`, `https://ipv6.${API}/json/` ]), normalise), (e) => e != null);
}

// Per-address class:
//   isp   - in one of the networks listed as the ISP's: a leak
//   exit  - the exit's own address or network
//   other - some other public network
//   local - not public (LAN, link-local, CGNAT): visible only to the site
//           that asked, never routed anywhere
function classify(e, role, exit_ips, exit_asns, isp) {
	if (!is_public(e.ip))
		return 'local';
	if (e.asn != null && isp[e.asn])
		return 'isp';
	if (role == 'exit' || e.ip in exit_ips || (e.asn != null && exit_asns[e.asn]))
		return 'exit';
	return 'other';
}

// Section verdict: none (nothing found), leak, ok, or check:
//   exit   - IPv4 and IPv6 exits in different networks and no ISP list, so
//            one of them may bypass the VPN
//   dns    - a resolver outside the exit network and no ISP list to say
//            whether it's the ISP's
//   webrtc - a public address that is neither the exit nor the ISP's
function verdict(entries, role, have_isp) {
	if (!length(entries))
		return 'none';
	if (length(filter(entries, (e) => e.class == 'isp')))
		return 'leak';
	if (role == 'exit')
		return !have_isp && length(uniq(map(entries, (e) => e.asn))) > 1 ? 'check' : 'ok';
	if (length(filter(entries, (e) => e.class == 'other')) && (role == 'webrtc' || !have_isp))
		return 'check';
	return 'ok';
}

// input: { exit: [ip], dns: [ip], webrtc: [ip] }; known: { ip: info } already
// looked up (skips a second request for them).
export function analyse(input, isp_asns, known) {
	known ??= {};
	const isp = {};
	for (let a in isp_asns ?? [])
		if (parse_asn(a) != null)
			isp[parse_asn(a)] = true;
	const lists = {};
	for (let k in [ 'exit', 'dns', 'webrtc' ])
		lists[k] = type(input?.[k]) == 'array' ? uniq(filter(input[k], valid_ip)) : [];
	const info = ip_info(filter([ ...lists.exit, ...lists.dns, ...lists.webrtc ], (ip) => !(ip in known)));
	for (let ip, e in known)
		info[ip] = e;

	const exit_ips = {}, exit_asns = {};
	for (let ip in lists.exit) {
		exit_ips[ip] = true;
		if (info[ip]?.asn != null)
			exit_asns[info[ip].asn] = true;
	}

	const report = { verdict: {} };
	for (let role in [ 'exit', 'dns', 'webrtc' ]) {
		report[role] = map(lists[role], (ip) => {
			const e = { ...(info[ip] ?? { ip, asn: null, isp: null, country: null, country_code: null, city: null }) };
			e.class = classify(e, role, exit_ips, exit_asns, isp);
			return e;
		});
		report.verdict[role] = verdict(report[role], role, length(keys(isp)) > 0);
	}
	return report;
}

// The whole test from the router itself: its exit addresses and the
// resolvers its own lookups reach (dnsmasq and whatever it forwards to).
export function router_test(isp_asns) {
	const exits = router_ips();
	const session = new_session();
	dns_lookups(session, DNS_LOOKUPS);
	const dns = dns_collect(session, DNS_SETTLE_MS);
	const known = {};
	for (let e in exits)
		known[e.ip] = e;
	const report = analyse({ exit: map(exits, (e) => e.ip), dns: dns.ips ?? [] }, isp_asns, known);
	report.errors = [];
	if (!length(exits))
		push(report.errors, `no answer from ${API}: is the router online?`);
	if (dns.error)
		push(report.errors, dns.error);
	else if (!length(dns.ips))
		push(report.errors, `${API} saw none of the router's lookups: is a DNS filter blocking ${API}?`);
	return report;
}
