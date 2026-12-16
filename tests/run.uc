'use strict';

// Offline tests; run through tests/run.sh, which puts the fake curl and
// uci first in the search paths.

import { writefile, readfile, mkdir, popen } from 'fs';
import * as leaktest from 'leaktest';

const STATE = getenv('STATE');
const ROOT = getenv('LEAKTEST_ROOT');
const UCODE = getenv('LEAKTEST_UCODE');
let passed = 0, failed = 0;

function check(name, ok, detail) {
	if (ok) {
		passed++;
	} else {
		failed++;
		warn(`FAIL ${name}${detail != null ? `: ${sprintf('%J', detail)}` : ''}\n`);
	}
}

function reset() {
	system([ 'sh', '-c', 'rm -rf "$STATE"/* && mkdir "$STATE/info"' ]);
}

function info(ip, asn, isp, country) {
	writefile(`${STATE}/info/${ip}.json`, sprintf('%J', {
		ip, as_number: asn, isp_name: isp, country_name: country, country_code: 'XX', city_name: 'Somewhere'
	}));
}

function log_lines(kind) {
	const text = readfile(`${STATE}/log`) ?? '';
	return filter(split(text, '\n'), (l) => length(l) && (!kind || index(l, `${kind} `) == 0 || l == kind));
}

function run(cmd) {
	const p = popen(`${cmd} 2>&1; echo "exit=$?"`, 'r');
	const out = p.read('all');
	p.close();
	return out;
}

// Networks used below (documentation ranges):
//   AS64500 the VPN exit, AS64501 the ISP, AS19281 a public resolver
function fixtures() {
	reset();
	info('203.0.113.10', 'AS64500', 'VPN Exit Ltd', 'Netherlands');
	info('203.0.113.53', 'AS64500', 'VPN Exit Ltd', 'Netherlands');
	info('198.51.100.53', 'AS64501', 'Home ISP', 'Germany');
	info('198.51.100.7', 'AS64501', 'Home ISP', 'Germany');
	info('9.9.9.9', 'AS19281', 'Quad9', 'Switzerland');
	info('2001:db8::10', 'AS64500', 'VPN Exit Ltd', 'Netherlands');
}

// --- basics ---
{
	const s = leaktest.new_session();
	check('session is 40 [a-z0-9]', leaktest.valid_session(s), s);
	check('sessions differ', s != leaktest.new_session());
	check('session rejects other input', !leaktest.valid_session('x; reboot') && !leaktest.valid_session(null));
	check('valid_ip', leaktest.valid_ip('192.0.2.1') && leaktest.valid_ip('2001:db8::1')
		&& !leaktest.valid_ip('192.0.2.1; rm') && !leaktest.valid_ip('example.com') && !leaktest.valid_ip(1));
	for (let ip in [ '10.0.0.1', '172.16.5.5', '192.168.1.1', '127.0.0.1', '169.254.1.1', '100.64.0.1', '::1', '::', 'fe80::1', 'fd00::1' ])
		check(`not public: ${ip}`, !leaktest.is_public(ip));
	for (let ip in [ '8.8.8.8', '172.32.0.1', '100.128.0.1', '2001:db8::1', '::2' ])
		check(`public: ${ip}`, leaktest.is_public(ip));
	check('parse_asn', leaktest.parse_asn('AS3320') == 3320 && leaktest.parse_asn('as7') == 7
		&& leaktest.parse_asn(12) == 12 && leaktest.parse_asn('AS') == null && leaktest.parse_asn('3320x') == null);
}

// --- DNS lookups and collect ---
{
	fixtures();
	writefile(`${STATE}/resolvers`, '203.0.113.53\n198.51.100.53\n');
	const s = leaktest.new_session();
	leaktest.dns_lookups(s, leaktest.DNS_LOOKUPS);
	const lookups = log_lines('lookup');
	check('one lookup per name', length(lookups) == leaktest.DNS_LOOKUPS, lookups);
	check('lookups use the session', length(filter(lookups, (l) => index(l, `lookup ${s} `) == 0)) == leaktest.DNS_LOOKUPS);
	check('every name is new', length(uniq(lookups)) == length(lookups));
	check('lookups run in parallel', length(log_lines('parallel')) == 1);

	const r = leaktest.dns_collect(s, 0);
	check('collect returns the resolvers', join(',', sort(r.ips)) == '198.51.100.53,203.0.113.53', r);
	check('collect connects to ipleak.net', length(filter(log_lines('connect-to'), (l) => match(l, /:443:ipleak\.net:443$/))) == 1);
	check('collect adds no lookup', length(log_lines('lookup')) == leaktest.DNS_LOOKUPS);

	writefile(`${STATE}/collect-fails`, '');
	check('collect without an answer is an error', leaktest.dns_collect(s, 0).error != null);

	reset();
	check('invalid session: error', leaktest.dns_lookups('nope', 3).error != null && leaktest.dns_collect('nope', 0).error != null);
	check('invalid session: no request', !length(log_lines()));
}

// --- ip_info ---
{
	fixtures();
	const r = leaktest.ip_info([ '203.0.113.10', '192.168.1.1', 'bogus', '192.0.2.99', '203.0.113.10' ]);
	check('info only for valid public addresses', join(',', sort(keys(r))) == '192.0.2.99,203.0.113.10', r);
	check('info normalised', r['203.0.113.10'].asn == 64500 && r['203.0.113.10'].isp == 'VPN Exit Ltd'
		&& r['203.0.113.10'].country == 'Netherlands');
	check('unknown address keeps nulls', r['192.0.2.99'].asn == null && r['192.0.2.99'].ip == '192.0.2.99');
	check('info fetched in one run, once per address', length(log_lines('info')) == 2 && length(log_lines('parallel')) == 1);
	check('no addresses: no request', length(keys(leaktest.ip_info([ '10.0.0.1' ]))) == 0 && length(log_lines('info')) == 2);
}

// --- analyse: classes and verdicts ---
function classes(list) {
	return join(',', map(list, (e) => `${e.ip}=${e.class}`));
}
{
	fixtures();
	let r = leaktest.analyse({ exit: [ '203.0.113.10' ], dns: [ '203.0.113.53' ], webrtc: [ '192.168.1.5', '203.0.113.10' ] }, []);
	check('resolver in the exit network: ok', r.verdict.dns == 'ok' && classes(r.dns) == '203.0.113.53=exit', r);
	check('WebRTC exit + LAN: ok', r.verdict.webrtc == 'ok' && classes(r.webrtc) == '192.168.1.5=local,203.0.113.10=exit', r.webrtc);
	check('exit without ISP list: ok', r.verdict.exit == 'ok');

	r = leaktest.analyse({ exit: [ '203.0.113.10' ], dns: [ '9.9.9.9' ], webrtc: [] }, []);
	check('other resolver, no ISP list: check', r.verdict.dns == 'check' && classes(r.dns) == '9.9.9.9=other', r);
	check('no WebRTC addresses: none', r.verdict.webrtc == 'none');

	r = leaktest.analyse({ exit: [ '203.0.113.10' ], dns: [ '9.9.9.9' ] }, [ 'AS64501' ]);
	check('other resolver, ISP listed elsewhere: ok', r.verdict.dns == 'ok', r);

	r = leaktest.analyse({ exit: [ '203.0.113.10' ], dns: [ '203.0.113.53', '198.51.100.53' ], webrtc: [ '198.51.100.7' ] }, [ '64501' ]);
	check('ISP resolver: leak', r.verdict.dns == 'leak' && classes(r.dns) == '203.0.113.53=exit,198.51.100.53=isp', r.dns);
	check('ISP address in WebRTC: leak', r.verdict.webrtc == 'leak', r.webrtc);

	r = leaktest.analyse({ exit: [ '203.0.113.10' ], webrtc: [ '9.9.9.9' ] }, [ 'AS64501' ]);
	check('unexpected public WebRTC address: check', r.verdict.webrtc == 'check', r.webrtc);

	r = leaktest.analyse({ exit: [ '198.51.100.7', '2001:db8::10' ], dns: [] }, [ 'AS64501' ]);
	check('exit in the ISP network: leak', r.verdict.exit == 'leak' && classes(r.exit) == '198.51.100.7=isp,2001:db8::10=exit', r.exit);
	check('no resolvers: none', r.verdict.dns == 'none');

	r = leaktest.analyse({ exit: [ '203.0.113.10', '2001:db8::10' ] }, []);
	check('IPv4 and IPv6 exits in one network: ok', r.verdict.exit == 'ok', r.exit);
	r = leaktest.analyse({ exit: [ '203.0.113.10', '198.51.100.7' ] }, []);
	check('exits in two networks, no ISP list: check', r.verdict.exit == 'check', r.exit);

	r = leaktest.analyse({ exit: [ 'x', '203.0.113.10' ], dns: 'nope', webrtc: [ '1.2.3.4; reboot' ] }, [ 'garbage' ]);
	check('invalid input dropped', length(r.exit) == 1 && length(r.dns) == 0 && length(r.webrtc) == 0, r);

	system([ 'sh', '-c', ': > "$STATE/log"' ]);
	r = leaktest.analyse({ exit: [ '203.0.113.10' ], dns: [ '203.0.113.53' ] }, [], { '203.0.113.10': { ip: '203.0.113.10', asn: 64500 } });
	check('known addresses not looked up again', join(',', log_lines('info')) == 'info 203.0.113.53', log_lines());
}

// --- router test, CLI and rpcd plugin (each waits DNS_SETTLE_MS once) ---
{
	fixtures();
	writefile(`${STATE}/router4.json`, readfile(`${STATE}/info/203.0.113.10.json`));
	writefile(`${STATE}/resolvers`, '203.0.113.53\n198.51.100.53\n');
	let r = leaktest.router_test([ 'AS64501' ]);
	check('router test: exit (no IPv6)', classes(r.exit) == '203.0.113.10=exit', r.exit);
	check('router test: ISP resolver found', r.verdict.dns == 'leak' && length(r.dns) == 2, r.dns);
	check('router test: no errors', length(r.errors) == 0, r.errors);
	check('router test: exit info not fetched twice', length(log_lines('info')) == 2, log_lines('info'));

	reset();
	writefile(`${STATE}/collect-fails`, '');
	r = leaktest.router_test([]);
	check('router test offline: errors', length(r.errors) == 2 && r.verdict.exit == 'none', r);

	fixtures();
	writefile(`${STATE}/router4.json`, readfile(`${STATE}/info/203.0.113.10.json`));
	r = leaktest.router_test([]);
	check('router test, lookups blocked: error', length(r.errors) == 1 && index(r.errors[0], 'saw none') >= 0, r.errors);

	fixtures();
	writefile(`${STATE}/router4.json`, readfile(`${STATE}/info/203.0.113.10.json`));
	writefile(`${STATE}/resolvers`, '198.51.100.53\n');
	writefile(`${STATE}/isp_asn`, 'AS64501\n');
	const cli = `${UCODE} ${ROOT}/leaktest/files/leaktest.cli`;
	let out = run(cli);
	check('CLI report shows the leak', index(out, 'DNS resolvers seen by ipleak.net: LEAK') >= 0
		&& index(out, '198.51.100.53') >= 0 && index(out, 'AS64501 Home ISP (Somewhere, Germany)') >= 0, out);
	check('CLI exits 1 on a leak', match(out, /exit=1\n$/) != null, out);
	out = run(`${cli} --json`);
	const j = json(substr(out, 0, index(out, 'exit=')));
	check('CLI --json', j?.verdict?.dns == 'leak' && match(out, /exit=0\n$/) != null, out);
	out = run(`${cli} info 9.9.9.9`);
	check('CLI info', index(out, '"isp": "Quad9"') >= 0, out);
	out = run(`${cli} info 'not-an-ip'`);
	check('CLI info rejects non-addresses', match(out, /exit=2\n$/) != null, out);
	out = run(`${cli} --bogus`);
	check('CLI usage', match(out, /exit=2\n$/) != null, out);

	const plugin = loadfile(`${ROOT}/luci-app-leaktest/root/usr/share/rpcd/ucode/luci.leaktest`)()['luci.leaktest'];
	const s = plugin.session.call();
	check('rpc session', leaktest.valid_session(s.session) && s.lookups == leaktest.DNS_LOOKUPS, s);
	check('rpc dns_collect validates', plugin.dns_collect.call({ args: { session: '$(reboot)' } }).error != null);
	r = plugin.analyse.call({ args: { exit: [ '203.0.113.10' ], dns: [ '198.51.100.53', '; reboot' ], webrtc: 'x' } });
	check('rpc analyse uses the ISP list', r.verdict.dns == 'leak' && length(r.dns) == 1 && length(r.webrtc) == 0, r);
	leaktest.dns_lookups(s.session, 2);
	r = plugin.dns_collect.call({ args: { session: s.session } });
	check('rpc dns_collect', join(',', r.ips) == '198.51.100.53', r);
	r = plugin.router_test.call();
	check('rpc router_test', r.verdict.dns == 'leak', r);
}

print(`${passed} passed, ${failed} failed\n`);
exit(failed ? 1 : 0);
