'use strict';
'require view';
'require form';
'require rpc';
'require uci';
'require dom';
'require ui';

/*
 * LuCI > Network > Leak test.
 *
 * The browser test runs here, in the browser that opened the page, because
 * that is the device being tested: its public addresses (api4/api6 of
 * ipify, which allow cross-origin reads), its WebRTC candidates (STUN servers from
 * uci) and its DNS lookups (fresh ipleak.net names). The router then
 * collects ipleak.net's result and looks up the networks (luci.leaktest
 * rpcd plugin), so no third-party site has to allow reads from this page.
 * The router test is the same, run from the router itself.
 */

const callSession = rpc.declare({ object: 'luci.leaktest', method: 'session' });
const callCollect = rpc.declare({ object: 'luci.leaktest', method: 'dns_collect', params: [ 'session' ] });
const callAnalyse = rpc.declare({ object: 'luci.leaktest', method: 'analyse', params: [ 'exit', 'dns', 'webrtc' ] });
const callRouter = rpc.declare({ object: 'luci.leaktest', method: 'router_test' });

/* Caps for requests the browser makes: a blocked or unreachable host must
 * end the test, not hang it. */
const FETCH_TIMEOUT = 5000;
/* ICE gathering ends by itself, but a STUN server that never answers keeps
 * some browsers gathering for ~40 s. Everything useful arrives well before. */
const ICE_TIMEOUT = 8000;

function publicAddress(url) {
	return fetch(url, { cache: 'no-store', signal: AbortSignal.timeout(FETCH_TIMEOUT) })
		.then(function(r) { return r.ok ? r.json() : null; })
		.then(function(j) { return j && j.ip ? j.ip : null; })
		.catch(function() { return null; });
}

/* The browser's public IPv4 and IPv6 addresses, as any website sees them. */
function browserAddresses() {
	return Promise.all([
		publicAddress('https://api4.ipify.org/?format=json'),
		publicAddress('https://api6.ipify.org/?format=json')
	]).then(function(ips) { return ips.filter(function(ip) { return ip; }); });
}

/* Addresses WebRTC hands to any page: null when WebRTC is off. Hostname
 * candidates (*.local, mDNS) hide the address and are counted separately. */
function webrtcAddresses(stun) {
	if (typeof RTCPeerConnection != 'function')
		return Promise.resolve(null);
	return new Promise(function(resolve) {
		const ips = {};
		let hidden = 0, done = false;
		const pc = new RTCPeerConnection({ iceServers: stun.length ? [ { urls: stun } ] : [] });
		const finish = function() {
			if (done) return;
			done = true;
			pc.close();
			resolve({ ips: Object.keys(ips), hidden: hidden });
		};
		pc.onicecandidate = function(ev) {
			if (!ev.candidate || !ev.candidate.candidate)
				return finish();
			const parts = ev.candidate.candidate.split(' ');
			const addr = ev.candidate.address || parts[4];
			if (!addr) return;
			if (/\.local$/.test(addr)) hidden++;
			else ips[addr] = true;
		};
		pc.createDataChannel('leaktest');
		pc.createOffer().then(function(o) { return pc.setLocalDescription(o); }).catch(finish);
		setTimeout(finish, ICE_TIMEOUT);
	});
}

/* Resolves fresh names of the session from this browser. Only the lookups
 * matter: the answers are opaque (no-cors) and ignored. */
function browserLookups(session, count) {
	const alphabet = 'abcdefghijklmnopqrstuvwxyz0123456789';
	const jobs = [];
	for (let i = 0; i < count; i++) {
		const bytes = crypto.getRandomValues(new Uint8Array(20));
		const label = Array.prototype.map.call(bytes, function(b) { return alphabet[b % alphabet.length]; }).join('');
		jobs.push(fetch('https://%s-%s.ipleak.net/dnsdetection/'.format(session, label),
			{ mode: 'no-cors', cache: 'no-store', signal: AbortSignal.timeout(FETCH_TIMEOUT) })
			.catch(function() {}));
	}
	return Promise.all(jobs);
}

const CLASSES = {
	exit: [ 'success', _('Exit network') ],
	isp: [ 'danger', _('ISP: leak') ],
	other: [ 'warning', _('Other network') ],
	local: [ '', _('Not public') ]
};

const VERDICTS = {
	exit: {
		ok: [ 'success', _('What websites see.') ],
		leak: [ 'danger', _('Leak: an address of your ISP. This traffic is not going through the VPN.') ],
		check: [ 'warning', _('Your addresses are in different networks, so one of them may bypass the VPN. Add your ISP\'s AS number below to tell.') ],
		none: [ 'danger', _('No public address found: is this device online?') ]
	},
	dns: {
		ok: [ 'success', _('No DNS leak.') ],
		leak: [ 'danger', _('DNS leak: your ISP\'s resolvers see the names you look up.') ],
		check: [ 'warning', _('Resolvers outside your exit network. That\'s fine for a DNS provider you chose, and a leak if they are your ISP\'s: add its AS number below to tell.') ],
		none: [ 'warning', _('No resolver seen. Is a DNS filter blocking ipleak.net?') ]
	},
	webrtc: {
		ok: [ 'success', _('No WebRTC leak.') ],
		leak: [ 'danger', _('WebRTC leak: pages can read an address of your ISP.') ],
		check: [ 'warning', _('WebRTC shows a public address that is neither your exit nor your ISP\'s.') ],
		none: [ 'success', _('WebRTC gave no addresses: nothing to leak.') ]
	}
};

function label(kind, text) {
	return E('span', { 'class': 'label' + (kind ? ' ' + kind : '') }, text);
}

function network(e) {
	return [ e.asn != null ? 'AS' + e.asn : null, e.isp ].filter(function(s) { return s; }).join(' ') || '-';
}

function place(e) {
	return [ e.city, e.country ].filter(function(s) { return s; }).join(', ') || '-';
}

function section(title, role, entries, verdict, extra) {
	const v = VERDICTS[role][verdict] || [ '', verdict ];
	const rows = entries.map(function(e) {
		const c = CLASSES[e.class] || [ '', e.class ];
		return E('tr', { 'class': 'tr' }, [
			E('td', { 'class': 'td' }, E('code', {}, e.ip)),
			E('td', { 'class': 'td' }, network(e)),
			E('td', { 'class': 'td' }, place(e)),
			E('td', { 'class': 'td' }, label(c[0], c[1]))
		]);
	});
	return E('div', { 'class': 'cbi-section' }, [
		E('h3', {}, title),
		E('p', {}, [ label(v[0], v[1]) ].concat(extra ? [ ' ', extra ] : [])),
		rows.length ? E('table', { 'class': 'table' }, [
			E('tr', { 'class': 'tr table-titles' }, [
				E('th', { 'class': 'th' }, _('Address')),
				E('th', { 'class': 'th' }, _('Network')),
				E('th', { 'class': 'th' }, _('Location')),
				E('th', { 'class': 'th' }, _('Status'))
			])
		].concat(rows)) : ''
	]);
}

return view.extend({
	load: function() {
		return uci.load('leaktest');
	},

	render: function() {
		this.resultNode = E('div');
		this.buttons = [
			E('button', { 'class': 'cbi-button cbi-button-action', 'click': ui.createHandlerFn(this, 'runBrowser') }, _('Test this browser')),
			E('button', { 'class': 'cbi-button cbi-button-action', 'click': ui.createHandlerFn(this, 'runRouter') }, _('Test the router'))
		];

		const m = new form.Map('leaktest', _('Settings'));
		const s = m.section(form.NamedSection, 'main', 'leaktest');
		let o = s.option(form.DynamicList, 'isp_asn', _('ISP networks'),
			_('AS numbers of your ISP, such as AS3320. Addresses and resolvers in them are reported as leaks. To find yours, run a test with the VPN off and copy the AS number from the Network column.'));
		o.placeholder = 'AS64496';
		o.validate = function(id, v) {
			return (!v || /^(AS|as)?[0-9]{1,10}$/.test(v)) ? true : _('Enter an AS number, such as AS3320');
		};
		o = s.option(form.DynamicList, 'stun', _('STUN servers'),
			_('Asked by the WebRTC test for this browser\'s public address.'));
		o.placeholder = 'stun:stun.example.com:3478';

		return m.render().then(L.bind(function(settings) {
			return E([], [
				E('h2', {}, _('Leak test')),
				E('div', { 'class': 'cbi-map-descr' }, [
					E('p', {}, _('Checks whether this browser, or the router itself, reveals more than it should: its public addresses, the DNS resolvers its lookups reach, and the addresses WebRTC gives to any page.')),
					E('p', {}, _('The tests contact third parties, who see the addresses tested: ipify.org (public address), the STUN servers below (WebRTC), and ipleak.net (DNS resolvers, and the network and location of every address).'))
				]),
				E('div', { 'class': 'cbi-section' }, [ E('p', {}, [ this.buttons[0], ' ', this.buttons[1] ]), this.resultNode ]),
				settings
			]);
		}, this));
	},

	busy: function(text) {
		this.buttons.forEach(function(b) { b.disabled = true; });
		dom.content(this.resultNode, E('p', { 'class': 'spinning' }, text));
	},

	idle: function() {
		this.buttons.forEach(function(b) { b.disabled = false; });
	},

	show: function(title, report, webrtc) {
		const nodes = [ E('h3', {}, title) ];
		(report.errors || []).forEach(function(e) { nodes.push(E('p', {}, label('danger', e))); });
		nodes.push(section(_('Public addresses'), 'exit', report.exit, report.verdict.exit));
		nodes.push(section(_('DNS resolvers'), 'dns', report.dns, report.verdict.dns));
		if (webrtc === null)
			nodes.push(section(_('WebRTC'), 'webrtc', [], 'none', _('(WebRTC is turned off in this browser.)')));
		else if (webrtc)
			nodes.push(section(_('WebRTC'), 'webrtc', report.webrtc, report.verdict.webrtc,
				webrtc.hidden ? _('%d local address(es) hidden by the browser (mDNS).').format(webrtc.hidden) : null));
		dom.content(this.resultNode, nodes);
	},

	fail: function(err) {
		dom.content(this.resultNode, E('p', {}, label('danger', err.message || String(err))));
	},

	runBrowser: function() {
		this.busy(_('Testing this browser…'));
		const stun = uci.get('leaktest', 'main', 'stun') || [];
		return callSession().then(function(s) {
			return Promise.all([
				browserAddresses(),
				webrtcAddresses(stun),
				browserLookups(s.session, s.lookups).then(function() { return callCollect(s.session); })
			]);
		}).then(L.bind(function(r) {
			const exits = r[0], webrtc = r[1], dns = r[2];
			return callAnalyse(exits, dns.ips || [], webrtc ? webrtc.ips : []).then(L.bind(function(report) {
				report.errors = [];
				if (dns.error)
					report.errors.push(dns.error);
				else if (!(dns.ips || []).length)
					report.errors.push(_('ipleak.net saw none of this browser\'s lookups. Is a DNS filter or a browser extension blocking ipleak.net?'));
				this.show(_('This browser'), report, webrtc);
			}, this));
		}, this)).catch(L.bind(this.fail, this)).finally(L.bind(this.idle, this));
	},

	runRouter: function() {
		this.busy(_('Testing the router…'));
		return callRouter().then(L.bind(function(report) {
			this.show(_('The router'), report);
		}, this)).catch(L.bind(this.fail, this)).finally(L.bind(this.idle, this));
	}
});
