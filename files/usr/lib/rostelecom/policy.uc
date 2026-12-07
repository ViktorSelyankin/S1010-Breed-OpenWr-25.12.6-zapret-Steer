import * as fs from 'fs';

const home = '/etc/rostelecom';
const active = '/etc/steer/spec.json';
const old_yaml = '/etc/steer/spec.yaml';
const listbase = '/etc/steer/lists/';
const zapretlist = '/opt/zapret/ipset/zapret-hosts-user.txt';
const tachyon = 'https://raw.githubusercontent.com/Dushnilin/tachyon-lists/main/release/';
const catalog = {
	ai: tachyon + 'domains/ai_all.lst',
	telegram: tachyon + 'domains/telegram.lst',
	ru: tachyon + 'subnets/geoip_ru.lst'
};

function domain(s) {
	if (length(s) > 253 || !match(s, /^[a-z0-9][a-z0-9.-]*\.[a-z][a-z0-9-]*$/))
		return false;
	for (let label in split(s, '.'))
		if (!match(label, /^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$/))
			return false;
	return true;
}

function lines(data, subnets, max_entries) {
	if (type(data) != 'string' || length(data) > 1024 * 1024)
		die('Слишком большой список.');
	let results = [], seen = {};
	for (let row in split(data, '\n')) {
		row = lc(trim(split(row, '#', 2)[0]));
		if (!row || seen[row])
			continue;
		if (subnets) {
			let parts = split(row, '/', 3);
			let address = iptoarr(parts[0]);
			if (!address || length(parts) > 2 || (length(parts) == 2 &&
			    (!match(parts[1], /^[0-9]{1,3}$/) || int(parts[1]) > length(address) * 8)))
				die('Некорректная подсеть: ' + substr(row, 0, 100));
		}
		else if (!domain(row))
			die('Некорректный домен: ' + substr(row, 0, 100));
		push(results, row);
		seen[row] = true;
		if (length(results) > max_entries)
			die('В списке слишком много записей.');
	}
	return results;
}

function quote(s) {
	return "'" + replace(s, /'/g, "'\\''") + "'";
}

function cmd(s) {
	let f = fs.popen(s + ' 2>&1', 'r');
	if (!f)
		return { code: 1, body: '' };
	let body = f.read('all');
	return { code: f.close(), body };
}

function check(result, message) {
	if (result.code)
		die(message + ' ' + substr(trim(result.body ?? ''), 0, 280));
	return result.body;
}

function dns_endpoint(row) {
	if (type(row) != 'string' || length(row) > 350)
		die('Некорректный адрес DNS.');
	let parts = split(trim(row), '=', 3), url = parts[0];
	let address = iptoarr(url);
	if (address)
		url = 'udp://' + (length(address) == 16 ? '[' + url + ']' : url);
	if (!match(url, /^(https|tls|tcp|udp):\/\/([a-zA-Z0-9.-]+|\[[a-fA-F0-9:]+\])(:[0-9]{1,5})?(\/[a-zA-Z0-9._~\/-]*)?$/) || length(parts) > 2)
		die('Введите DNS в виде https://имя/dns-query или udp://адрес. IP для запуска DoH можно указать после знака =.');
	let result = { url };
	if (length(parts) == 2) {
		result.ips = split(parts[1], ',');
		if (length(result.ips) > 4)
			die('Укажите до четырёх IP-адресов одного DNS.');
		for (let ip in result.ips)
			if (!iptoarr(ip))
				die('Некорректный IP-адрес DNS.');
	}
	return result;
}

function dns_rows(s) {
	if (type(s) != 'string' || length(s) > 1600)
		die('Некорректный список DNS.');
	let rows = filter(map(split(s, '\n'), v => trim(v)), v => length(v));
	if (!length(rows) || length(rows) > 4)
		die('Укажите от одного до четырёх DNS, по одному на строку.');
	return map(rows, dns_endpoint);
}

function defaults() {
	return {
		vpn: trim(fs.readfile(listbase + 'vpn.dom') ?? ''),
		direct: '',
		zapret: trim(fs.readfile(listbase + 'zapret.dom') ?? ''),
		vpn_dns: 'https://dns.quad9.net/dns-query=9.9.9.9,149.112.112.112\nhttps://cloudflare-dns.com/dns-query=1.1.1.1,1.0.0.1',
		zapret_dns: 'https://cloudflare-dns.com/dns-query=1.1.1.1,1.0.0.1\nhttps://dns.quad9.net/dns-query=9.9.9.9,149.112.112.112',
		dns_through_vpn: true,
		geoip: false,
		vpn_cidrs: '',
		direct_cidrs: ''
	};
}

function stored() {
	return json(fs.readfile(home + '/settings.json') ?? 'null') ?? defaults();
}

function download(key) {
	// All requests here are to explicit, built-in HTTPS catalog URLs.
	let dir = fs.mkdtemp('/tmp/rostelecom-list.XXXXXX');
	if (!dir)
		die('Нет места для загрузки списка.');
	let file = dir + '/list', text;
	try {
		check(cmd('/usr/bin/curl -fSs --proto =https --connect-timeout 6 --max-time 18 --max-filesize 1048576 -o ' +
		    quote(file) + ' ' + quote(catalog[key])), 'Список недоступен.');
		text = fs.readfile(file, 1048577);
	}
	catch (e) {
		fs.unlink(file);
		fs.rmdir(dir);
		die(e.message);
	}
	fs.unlink(file);
	fs.rmdir(dir);
	return text;
}

function save_file(path, data, mode) {
	let tmp = path + '.new';
	if (fs.writefile(tmp, data) != length(data) || !fs.chmod(tmp, mode ?? 0600) || !fs.rename(tmp, path))
		die('Не удалось сохранить файл. Проверьте свободное место.');
}

function add_dns(spec, group, servers, out) {
	let ids = [];
	for (let i, endpoint in servers) {
		let name = group + '_' + i;
		if (out)
			endpoint.out = out;
		spec.dns.upstreams[name] = endpoint;
		push(ids, name);
	}
	spec.dns.upstreams[group] = { servers: ids, mode: 'failover' };
}

function add_list(spec, name, filename, content, field, out, dns) {
	if (!length(content))
		return;
	save_file(filename, join('\n', content) + '\n');
	spec.lists[name] = { [field]: filename };
	let rule = { name, to: [name], out };
	if (dns)
		rule.dns = dns;
	if (out == 'direct' && field == 'domains_file')
		rule.resolve = 'realip';
	push(spec.rules, rule);
}

function save(s) {
	if (fs.access('/tmp/rostelecom-strategy.lock'))
		die('Дождитесь окончания подбора стратегии.');
	if (!length(fs.readfile('/etc/steer/sub.txt') ?? ''))
		die('Сначала импортируйте подписку как основную в Splify2.');
	let vpn = lines(s.vpn, false, 5000);
	let direct = lines(s.direct, false, 5000);
	let zapret = lines(s.zapret, false, 5000);
	let vd = dns_rows(s.vpn_dns), zd = dns_rows(s.zapret_dns);
	let vpn_cidrs = lines(s.vpn_cidrs ?? '', true, 5000);
	let direct_cidrs = lines(s.direct_cidrs ?? '', true, 5000);
	let geo = s.geoip ? lines(download('ru'), true, 30000) : [];
	if (s.geoip && length(geo) < 1000)
		die('Получен неполный список GeoIP.');
	fs.mkdir(home, 0700);
	let staging = fs.mkdtemp(home + '/rules.XXXXXX');
	if (!staging)
		die('Не удалось создать каталог правил.');
	let previous = fs.readfile(active), yaml = fs.readfile(old_yaml);
	let target = previous != null ? active : old_yaml;
	let old_hosts = fs.readfile(zapretlist);
	let spec = {
		version: 2, lan: { devices: ['br-lan'] }, lists: {}, rules: [],
		outputs: { direct: { kind: 'direct' }, vpn: { kind: 'tunnel', protocol: 'vless',
			subscription: '/etc/steer/sub.txt', active: 1, pick: 'order', on_fail: 'drop' } },
		dns: { cache: 128, bootstrap: ['1.1.1.1', '9.9.9.9'], upstreams: {} }
	};
	let applied = false;
	let running = !cmd('/etc/init.d/steer running').code;
	try {
		if (previous != null && yaml != null)
			die('Steer одновременно содержит spec.json и spec.yaml. Устраните конфликт перед сохранением.');
		add_dns(spec, 'vpn_resolvers', vd, s.dns_through_vpn ? 'vpn' : null);
		add_dns(spec, 'zapret_resolvers', zd, null);
		add_list(spec, 'manual_direct', staging + '/direct', direct, 'domains_file', 'direct', null);
		add_list(spec, 'manual_direct_ips', staging + '/direct-ips', direct_cidrs, 'prefixes_file', 'direct', null);
		add_list(spec, 'vpn_domains', staging + '/vpn', vpn, 'domains_file', 'vpn', 'vpn_resolvers');
		spec.lists.telegram = { prefixes_file: listbase + 'telegram-ip.lst' };
		push(spec.rules, { name: 'telegram_addresses', to: ['telegram'], out: 'vpn' });
		add_list(spec, 'vpn_ips', staging + '/vpn-ips', vpn_cidrs, 'prefixes_file', 'vpn', null);
		add_list(spec, 'zapret_dns', staging + '/zapret', zapret, 'domains_file', 'direct', 'zapret_resolvers');
		add_list(spec, 'geoip_ru', staging + '/geoip', geo, 'prefixes_file', 'direct', null);
		save_file(staging + '/spec.json', sprintf('%J\n', spec));
		check(cmd('/usr/sbin/steer plugin install vless'), 'Плагин VLESS недоступен.');
		check(cmd('/usr/sbin/steer apply --dry-run --spec ' + quote(staging + '/spec.json')),
		    'Движок отклонил правила.');
		if (previous && !fs.access(home + '/before-panel.json'))
			save_file(home + '/before-panel.json', previous);
		if (yaml && !fs.access(home + '/before-panel.yaml'))
			save_file(home + '/before-panel.yaml', yaml);
		save_file(target, sprintf('%J\n', spec));
		applied = true;
		save_file(zapretlist, join('\n', zapret) + '\n', 0644);
		check(cmd('/etc/init.d/steer ' + (running ? 'reload' : 'start')), 'Steer не применил настройки.');
		if (!cmd('/etc/init.d/zapret running').code)
			check(cmd('/etc/init.d/zapret restart'), 'Zapret не применил список.');
		check(cmd('/etc/init.d/steer enable'), 'Не удалось включить Steer при запуске.');
		save_file(home + '/settings.json', sprintf('%J\n', {
			vpn: s.vpn, direct: s.direct, zapret: s.zapret, vpn_dns: s.vpn_dns, zapret_dns: s.zapret_dns,
			dns_through_vpn: !!s.dns_through_vpn, geoip: !!s.geoip,
			vpn_cidrs: s.vpn_cidrs ?? '', direct_cidrs: s.direct_cidrs ?? ''
		}));
		for (let dir in fs.glob(home + '/rules.*'))
			if (dir != staging)
				cmd('/bin/rm -rf -- ' + quote(dir));
	}
	catch (e) {
		if (applied) {
			if ((previous ?? yaml) != null)
				save_file(target, previous ?? yaml);
			else
				fs.unlink(target);
			if (old_hosts != null) save_file(zapretlist, old_hosts, 0644); else fs.unlink(zapretlist);
			cmd('/etc/init.d/steer ' + (running ? 'reload' : 'stop'));
			if (!cmd('/etc/init.d/zapret running').code) cmd('/etc/init.d/zapret restart');
		}
		cmd('/bin/rm -rf -- ' + quote(staging));
		die(e.message);
	}
	return { ok: true };
}

const methods = {
	state: {},
	import_list: { name: '' },
	test_dns: { servers: '', tunnel: false },
	save: { settings: {} },
	strategy_start: {},
	strategy_status: {},
	strategy_apply: { name: '' }
};

function dispatch(method, a) {
	switch (method) {
	case 'state':
		return stored();
	case 'import_list':
		if (a.name != 'ai' && a.name != 'telegram') die('Неизвестный список.');
		return { text: join('\n', lines(download(a.name), false, 5000)) };
	case 'test_dns':
		let rows = dns_rows(a.servers);
		if (a.tunnel && cmd('/etc/init.d/steer running').code)
			die('Сначала сохраните настройки и запустите VPN.');
		let args = map(rows, r => quote(r.url + (r.ips ? '=' + join(',', r.ips) : '')));
		return { result: json(check(cmd('/usr/sbin/steer dns-probe --timeout 4500 --name example.com ' +
		    (a.tunnel ? '--out vpn ' : '') + join(' ', args)), 'Проверка DNS не запустилась.')) };
	case 'save':
		return save(a.settings);
	case 'strategy_start':
		check(cmd('/usr/lib/rostelecom/strategy start 9>&-'), 'Не удалось запустить подбор.');
		return { ok: true };
	case 'strategy_status':
		return { text: fs.readfile('/tmp/rostelecom-strategy.tsv', 10240) ?? '',
		    running: fs.access('/tmp/rostelecom-strategy.lock') };
	case 'strategy_apply':
		if (!match(a.name ?? '', /^(manager-v(10|[1-9])|flowseal-(general|alt))$/))
			die('Неизвестная стратегия.');
		check(cmd('/usr/lib/rostelecom/strategy apply ' + quote(a.name)), 'Не удалось применить стратегию.');
		return { ok: true };
	default:
		die('Неизвестная команда.');
	}
}

if (ARGV[0] == 'list') {
	print(sprintf('%J\n', methods));
}
else if (ARGV[0] == 'call') {
	try {
		print(sprintf('%J\n', dispatch(ARGV[1], json(fs.stdin.read('all')) ?? {})));
	}
	catch (e) {
		print(sprintf('%J\n', { error: e.message }));
	}
}
