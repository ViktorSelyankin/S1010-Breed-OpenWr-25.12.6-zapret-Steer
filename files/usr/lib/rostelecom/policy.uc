import * as fs from 'fs';

const home = '/etc/rostelecom';
// Steer 2.4.6 derives this kernel name from the logical WARP member "vpn.1".
const warp_device = 'iff6245726';
const active = '/etc/steer/spec.json';
const old_yaml = '/etc/steer/spec.yaml';
const listbase = '/etc/steer/lists/';
const zapretlist = '/opt/zapret/ipset/zapret-hosts-user.txt';
const zapretexclude = '/opt/zapret/ipset/zapret-hosts-user-exclude.txt';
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
		direct_cidrs: '',
		connection: 'subscription',
		services: {}
	};
}

function stored() {
	return json(fs.readfile(home + '/settings.json') ?? 'null') ?? defaults();
}

function save_file(path, data, mode) {
	let tmp = path + '.new';
	if (fs.writefile(tmp, data) != length(data) || !fs.chmod(tmp, mode ?? 0600) || !fs.rename(tmp, path))
		die('Не удалось сохранить файл. Проверьте свободное место.');
}


const sources = {
	tachyon: 'https://raw.githubusercontent.com/Dushnilin/tachyon-lists/main/',
	splify: 'https://raw.githubusercontent.com/splify2/splify2-lists/main/'
};
const cache = home + '/catalog';

function fetch(url, limit, redirect) {
	let dir = fs.mkdtemp('/tmp/rostelecom-list.XXXXXX');
	if (!dir)
		die('Нет места для загрузки списка.');
	let file = dir + '/list', data, error;
	try {
		check(cmd('/usr/bin/curl -fSs --proto =https --proto-redir =https ' +
		    (redirect ? '--location --max-redirs 3 ' : '') + '--connect-timeout 5 --max-time 12 --max-filesize ' +
		    limit + ' -o ' + quote(file) + ' ' + quote(url)), 'Список недоступен.');
		data = fs.readfile(file, limit + 1);
		if (!length(data) || length(data) > limit)
			die('Получен пустой или слишком большой файл.');
	}
	catch (e) { error = e.message; }
	fs.unlink(file);
	fs.rmdir(dir);
	if (error) die(error);
	return data;
}

function download(key) {
	return fetch(catalog[key], 1048576);
}

function list_path(path) {
	return type(path) == 'string' && length(path) <= 255 &&
	    match(path, /^[a-zA-Z0-9_][a-zA-Z0-9_./!+-]*\.lst$/) && index(path, '..') < 0;
}

function cache_dirs() {
	fs.mkdir(home, 0700);
	fs.mkdir(cache, 0700);
}

function manifest(source, refresh) {
	let path = cache + '/' + source + '.json';
	let saved = fs.readfile(path), m;
	if (!refresh && saved) return json(saved);
	const splify = source == 'splify';
	try {
		let input = json(fetch(sources[source] + (splify ? 'lists.json' : 'release/catalog.json'), 1048576));
		let entries = splify ? input.domain_lists : input.lists;
		if (type(entries) != 'array' || !length(entries))
			die('Источник вернул неизвестный формат каталога.');
		m = {};
		for (let e in entries) {
			if (type(e.id) != 'string' || !match(e.id, /^[a-zA-Z0-9_!:.-]{1,100}$/))
				continue;
			let dom = splify ? (e.kind == 'domains' ? e.file : null) : e.files?.domains;
			let ip = splify ? (e.kind == 'subnets' ? e.file : null) : e.files?.subnets;
			let binary = splify && e.format == 'srs' && type(e.url) == 'string' &&
			    match(e.url, /^https:\/\/github\.com\/[a-zA-Z0-9._-]+\/[a-zA-Z0-9._-]+\/releases\/(download\/[a-zA-Z0-9._-]+|latest\/download)\/[a-zA-Z0-9._!+-]+\.srs$/) ? e.url : null;
			if (!list_path(dom) && !list_path(ip) && !binary) continue;
			let title = e.name_ru ?? e.title ?? e.id;
			m[e.id] = { title: substr(title, 0, 100),
				srs: binary, dom: !binary && list_path(dom) ? (splify ? 'lists/' : '') + dom : null,
				ip: list_path(ip) ? (splify ? 'lists/' : '') + ip : null };
		}
		if (!length(keys(m))) die('Каталог пуст.');
		cache_dirs();
		save_file(path, sprintf('%J', m));
	}
	catch (e) {
		if (saved) return json(saved);
		die(e.message);
	}
	return m;
}

function service_list(source, id, type_name, path, refresh) {
	let file = cache + '/' + source + '-' + id + '-' + type_name;
	let old = fs.readfile(file);
	if (old && !refresh) return split(trim(old), '\n');
	try {
		let rows = lines(fetch(sources[source] + path, 524288), type_name == 'ip', 5000);
		if (!length(rows)) die('Список сервиса пуст.');
		save_file(file, join('\n', rows) + '\n');
		return rows;
	}
	catch (e) {
		if (old) return split(trim(old), '\n');
		die(e.message);
	}
}

function service_srs(source, id, url, refresh) {
	let file = cache + '/' + source + '-' + id + '.srs';
	if (!refresh && fs.access(file)) return file;
	try {
		let raw = fetch(url, 131072, true);
		if (substr(raw, 0, 3) != 'SRS') die('Источник вернул файл неизвестного формата.');
		save_file(file, raw);
	}
	catch (e) {
		if (!fs.access(file)) die(e.message);
	}
	return file;
}

function zapret_srs(file) {
	let dir = fs.mkdtemp('/tmp/rostelecom-srs.XXXXXX');
	if (!dir) die('Не удалось создать временный каталог.');
	let output = dir + '/domains', prefixes = dir + '/ip';
	let rows, error;
	try {
		check(cmd('/usr/sbin/steer srs-read ' + quote(file) + ' --out ' + quote(output) +
		    ' --prefixes-out ' + quote(prefixes)), 'Этот SRS не подходит для доменного списка Zapret.');
		rows = map(split(fs.readfile(output, 524289) ?? '', '\n'), row => replace(row, /^=/, ''));
		rows = filter(rows, domain);
		if (!length(rows)) die('В SRS нет обычных доменов для Zapret.');
	}
	catch (e) { error = e.message; }
	fs.unlink(output);
	fs.unlink(prefixes);
	fs.rmdir(dir);
	if (error) die(error);
	return rows;
}

function resolve_services(selected, refresh) {
	let result = { vpn: [], direct: [], zapret: [], vpn_ip: [], direct_ip: [], direct_srs: [], vpn_srs: [] }, manifests = {};
	let deadline = time() + 55;
	let ids = keys(selected ?? {});
	if (length(ids) > 18) die('Для S1010 одновременно доступно до 18 каталожных наборов.');
	for (let key in ids) {
		if (time() > deadline) die('Загрузка списков заняла слишком много времени. Повторите сохранение.');
		let pair = match(key, /^(tachyon|splify)\/([a-zA-Z0-9_!:.-]{1,100})$/);
		let route = selected[key];
		if (!pair || (route != 'vpn' && route != 'direct' && route != 'zapret'))
			die('Неизвестный сервис или маршрут.');
		let src = pair[1], id = pair[2];
		manifests[src] ??= manifest(src, refresh);
		let row = manifests[src][id];
		if (!row) die('Сервис исчез из каталога: ' + id);
		if (row.srs) {
			let bin = service_srs(src, id, row.srs, refresh);
			if (route == 'zapret')
				result.zapret = uniq([...result.zapret, ...zapret_srs(bin)]);
			else
				push(result[route + '_srs'], bin);
		}
		if (route == 'zapret' && !row.dom && !row.srs) die('Zapret требует список доменов: ' + row.title);
		if (row.dom)
			result[route] = uniq([...result[route], ...service_list(src, id, 'dom', row.dom, refresh)]);
		if (row.ip && route != 'zapret')
			result[route + '_ip'] = uniq([...result[route + '_ip'], ...service_list(src, id, 'ip', row.ip, refresh)]);
	}
	for (let kind in keys(result))
		if (length(result[kind]) > 12000) die('Выбранные списки превышают лимит S1010.');
	return result;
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

function connection_probe(out) {
	let command = '/usr/sbin/steer dns-probe --timeout 4000 --name example.com --out ' + out +
	    ' https://dns.quad9.net/dns-query=9.9.9.9 https://cloudflare-dns.com/dns-query=1.1.1.1';
	let reply = cmd(command);
	try {
		if (!reply.code) {
			for (let row in json(reply.body)?.results ?? [])
				if (row.ok) return true;
		}
	}
	catch (e) {}
	return false;
}

function warp_status() {
	let r = cmd('/usr/sbin/steer ctl warp-status vpn');
	if (r.code) return null;
	try {
		let status = json(r.body);
		for (let slot in status?.members ?? []) {
			if (slot.reason == 'register_outcome_unknown')
				return 'Cloudflare не подтвердил регистрацию WARP. Повторный запуск использует сохранённое состояние.';
			if (slot.reason == 'registration_failed')
				return 'Не удалось связаться с API регистрации Cloudflare. Проверьте подключение к интернету.';
		}
		if (status?.phase == 'starting') return 'WARP регистрируется. Проверьте состояние через минуту.';
	}
	catch (e) {}
	return null;
}


function vless_nodes() {
	if (!length(fs.readfile('/etc/steer/sub.txt') ?? '')) return [];
	let reply = check(cmd('/usr/sbin/steer vless-nodes /etc/steer/sub.txt'), 'Не удалось прочитать список серверов.');
	return json(reply)?.nodes ?? [];
}

function node_key(node) {
	return sprintf('%J', [node.name ?? '', node.host ?? '', node.port ?? 0, node.type ?? '', node.security ?? '']);
}

function active_vless_node() {
	let reply = cmd('/usr/sbin/steer ctl helper vpn');
	if (reply.code) return null;
	try {
		for (let line in split(trim(reply.body), '\n')) {
			let row = json(line);
			if (row?.stdout) row = json(trim(row.stdout));
			if (row?.helper == 'vless' && row.up && length(row.active))
				return row.active[0];
		}
	}
	catch (e) {}
	return null;
}

function vpn_servers() {
	let settings = stored();
	let nodes = vless_nodes();
	let selected = null, current = null, index = settings.connection == 'warp' ? null : active_vless_node();
	for (let node in nodes) {
		if (settings.vpn_node && node_key(node) == settings.vpn_node) selected = node.index;
		if (index != null && node.index == index)
			current = { index: node.index, name: node.name || ('Сервер ' + (node.index + 1)) };
	}
	return { selected, current, auto: !settings.vpn_node,
		nodes: map(nodes, node => ({ index: node.index, name: node.name || ('Сервер ' + (node.index + 1)),
			transport: node.type ?? '', country: node.cc ?? '' })) };
}

function save(s, refresh) {
	if (fs.access('/tmp/rostelecom-strategy.lock'))
		die('Дождитесь окончания подбора стратегии.');
	let connection = s.connection == 'warp' ? 'warp' : 'subscription';
	let has_sub = length(fs.readfile('/etc/steer/sub.txt') ?? '') > 0;
	let chosen = resolve_services(s.services, refresh);
	let dnsout = connection == 'warp' ? 'vpn_dns' : 'vpn';
	let requested_node = exists(s, 'vpn_node') ? s.vpn_node : (stored().vpn_node ?? null);
	let pinned = null;
	if (requested_node && has_sub) {
		let nodes = vless_nodes();
		for (let node in nodes) {
			if (node_key(node) != requested_node) continue;
			let same = filter(nodes, other => other.name == node.name);
			pinned = node.name && length(same) == 1 ? node.name : node.index;
			break;
		}
		if (pinned == null) die('Выбранного сервера больше нет в подписке. Выберите другой или включите автоподбор.');
	}
	let vpn = lines(s.vpn, false, 5000);
	let direct = lines(s.direct, false, 5000);
	let zapret = uniq([...lines(s.zapret, false, 5000), ...chosen.zapret]);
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
	let old_hosts = fs.readfile(zapretlist), old_exclusions = fs.readfile(zapretexclude);
	let base_exclusions = home + '/before-panel-zapret-exclude';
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
		if (connection == 'warp') {
			spec.outputs.vpn = { kind: 'warp', transport: 'masque', count: 1, pick: 'order',
				optimization: false, ipv6: s.warp_ipv6 === false ? 'off' : 'nat', on_fail: 'drop' };
			// Named DNS endpoint bound to the single TUN instead of the generated group member.
			spec.outputs.vpn_dns = { kind: 'interface', device: warp_device, on_fail: 'drop' };
			// A stored subscription is available to warpbox for API registration.
			// Client traffic and the DoH group still use the MASQUE device.
			if (has_sub)
				spec.outputs.registration_vless = { kind: 'tunnel', protocol: 'vless',
					subscription: '/etc/steer/sub.txt', active: 1, pick: 'order', on_fail: 'drop' };
		}
		else if (!has_sub)
			spec.outputs.vpn = { kind: 'block' };
		if (pinned != null && connection == 'subscription')
			spec.outputs.vpn.nodes = [pinned];
		add_dns(spec, 'vpn_resolvers', vd, (connection == 'warp' || (has_sub && s.dns_through_vpn)) ? dnsout : null);
		add_dns(spec, 'zapret_resolvers', zd, null);
		add_list(spec, 'manual_direct', staging + '/direct', direct, 'domains_file', 'direct', null);
		add_list(spec, 'manual_direct_ips', staging + '/direct-ips', direct_cidrs, 'prefixes_file', 'direct', null);
		add_list(spec, 'catalog_direct', staging + '/catalog-direct', chosen.direct, 'domains_file', 'direct', null);
		add_list(spec, 'catalog_direct_ips', staging + '/catalog-direct-ips', chosen.direct_ip, 'prefixes_file', 'direct', null);
		if (length(chosen.direct_srs)) {
			spec.lists.direct_binary = { srs: chosen.direct_srs };
			push(spec.rules, { name:'direct_binary', to:['direct_binary'], out:'direct', resolve:'realip' });
		}
		if (length(chosen.vpn_srs)) {
			spec.lists.vpn_binary = { srs: chosen.vpn_srs };
			let rule = { name:'vpn_binary', to:['vpn_binary'], out:'vpn' };
			if (has_sub || connection == 'warp') rule.dns = 'vpn_resolvers';
			push(spec.rules, rule);
		}
		add_list(spec, 'vpn_domains', staging + '/vpn', uniq([...vpn, ...chosen.vpn]), 'domains_file', 'vpn', spec.outputs.vpn.kind == 'block' ? null : 'vpn_resolvers');
		spec.lists.telegram = { prefixes_file: listbase + 'telegram-ip.lst' };
		push(spec.rules, { name: 'telegram_addresses', to: ['telegram'], out: 'vpn' });
		add_list(spec, 'vpn_ips', staging + '/vpn-ips', uniq([...vpn_cidrs, ...chosen.vpn_ip]), 'prefixes_file', 'vpn', null);
		add_list(spec, 'zapret_dns', staging + '/zapret', zapret, 'domains_file', 'direct', 'zapret_resolvers');
		add_list(spec, 'geoip_ru', staging + '/geoip', geo, 'prefixes_file', 'direct', null);
		save_file(staging + '/spec.json', sprintf('%J\n', spec));
		if (connection == 'warp')
			check(cmd('/usr/sbin/steer plugin ensure warpbox' + (has_sub ? ' vless' : '')), 'Плагин WARP недоступен.');
		else if (has_sub)
			check(cmd('/usr/sbin/steer plugin ensure vless'), 'Плагин VLESS недоступен.');
		let plan = check(cmd('/usr/sbin/steer apply --dry-run --spec ' + quote(staging + '/spec.json')),
		    'Движок отклонил правила.');
		if (connection == 'warp' &&
		    index(plan, 'oifname != "' + warp_device + '" counter drop comment "steer-guard:vpn.1"') < 0)
			die('Steer не подтвердил привязку к рабочему устройству WARP. Настройки не изменены.');
		if (previous && !fs.access(home + '/before-panel.json'))
			save_file(home + '/before-panel.json', previous);
		if (yaml && !fs.access(home + '/before-panel.yaml'))
			save_file(home + '/before-panel.yaml', yaml);
		save_file(target, sprintf('%J\n', spec));
		applied = true;
		save_file(zapretlist, join('\n', zapret) + '\n', 0644);
		if (!fs.access(base_exclusions)) save_file(base_exclusions, old_exclusions ?? '');
		let preserved = filter(split(fs.readfile(base_exclusions) ?? '', '\n'), row => length(row));
		let excluded = uniq([...preserved, ...direct, ...chosen.direct, ...vpn, ...chosen.vpn]);
		save_file(zapretexclude, join('\n', excluded) + '\n', 0644);
		check(cmd('/etc/init.d/steer ' + (running ? 'reload' : 'start')), 'Steer не применил настройки.');
		if (!cmd('/etc/init.d/zapret running').code)
			check(cmd('/etc/init.d/zapret restart'), 'Zapret не применил список.');
		check(cmd('/etc/init.d/steer enable'), 'Не удалось включить Steer при запуске.');
		save_file(home + '/settings.json', sprintf('%J\n', {
			vpn: s.vpn, direct: s.direct, zapret: s.zapret, vpn_dns: s.vpn_dns, zapret_dns: s.zapret_dns,
			dns_through_vpn: !!s.dns_through_vpn, geoip: !!s.geoip,
			vpn_cidrs: s.vpn_cidrs ?? '', direct_cidrs: s.direct_cidrs ?? '',
			connection, vpn_node: requested_node, warp_ipv6: s.warp_ipv6 !== false, services: s.services ?? {}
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
			if (old_exclusions != null) save_file(zapretexclude, old_exclusions, 0644); else fs.unlink(zapretexclude);
			cmd('/etc/init.d/steer ' + (running ? 'reload' : 'stop'));
			if (!cmd('/etc/init.d/zapret running').code) cmd('/etc/init.d/zapret restart');
		}
		cmd('/bin/rm -rf -- ' + quote(staging));
		die(e.message);
	}
	return { ok: true };
}


function connect(s, link) {
	if (fs.access('/tmp/rostelecom-strategy.lock')) die('Дождитесь окончания подбора стратегии.');
	if (s?.connection == 'warp') return save(s);
	if (!length(trim(link ?? ''))) {
		if (!length(fs.readfile('/etc/steer/sub.txt') ?? ''))
			die('Добавьте HTTPS-ссылку на подписку.');
		return save(s);
	}
	link = trim(link);
	if (length(link) > 4096 || length(link) <= 8 || substr(link, 0, 8) != 'https://' ||
	    match(link, /[[:space:][:cntrl:]]/))
		die('Вставьте HTTPS-ссылку на VLESS-подписку.');
	// sub-fetch belongs to the VLESS plugin and is absent on a clean image.
	check(cmd('/usr/sbin/steer plugin ensure vless'), 'Не удалось установить плагин для импорта VLESS.');
	let dir = fs.mkdtemp('/tmp/rostelecom-sub.XXXXXX');
	if (!dir) die('Не удалось создать временный каталог.');
	let subscription = '/etc/steer/sub.txt', config = '/etc/config/splify2';
	let old_sub = fs.readfile(subscription), old_uci = fs.readfile(config);
	let info = '/etc/steer/sub.userinfo', old_info = fs.readfile(info);
	let file = dir + '/reply';
	let error;
	try {
		let proc = fs.popen('/usr/libexec/rpcd/splify2 call sub_set > ' + quote(file) + ' 2>/dev/null', 'w');
		if (!proc) die('Не удалось обратиться к менеджеру подписок.');
		proc.write(sprintf('%J\n', { name: 'main', url: link }));
		let code = proc.close();
		let reply = null;
		try { reply = json(fs.readfile(file) ?? 'null'); } catch (e) {}
		if (code || !reply || reply.error || !length(fs.readfile(subscription) ?? ''))
			die('Загрузчик подписок не получил список узлов. Проверьте адрес подписки и доступ к нему через WAN.');
		if (reply.usable != null && int(reply.usable) == 0)
			die('В загруженной подписке нет поддерживаемых узлов VLESS.');
		s.vpn_node = null;
		save(s);
	}
	catch (e) {
		error = e.message;
		for (let pair in [[subscription, old_sub], [config, old_uci], [info, old_info]]) {
			if (pair[1] != null) save_file(pair[0], pair[1]); else fs.unlink(pair[0]);
		}
		cmd('/etc/init.d/steer reload');
	}
	fs.unlink(file);
	fs.rmdir(dir);
	if (error) die(error);
	return { ok: true };
}

function select_vpn_server(mode, index) {
	let settings = stored();
	if (settings.connection == 'warp') die('Для выбора сервера включите режим VLESS-подписки.');
	if (mode == 'auto') {
		settings.vpn_node = null;
		return save(settings);
	}
	let nodes = vless_nodes();
	if (!length(nodes)) die('В подписке нет серверов.');
	if (mode == 'next') {
		let current = settings.vpn_node ? null : active_vless_node();
		let position = -1;
		for (let i, node in nodes) {
			if (settings.vpn_node ? node_key(node) == settings.vpn_node : (current != null && node.index == current)) {
				position = i;
				break;
			}
		}
		index = nodes[(position + 1) % length(nodes)].index;
	}
	else if (mode != 'pin' || type(index) != 'int')
		die('Неверный номер сервера.');
	for (let node in nodes) {
		if (node.index != index) continue;
		settings.vpn_node = node_key(node);
		save(settings);
		return { ok: true, name: node.name || ('Сервер ' + (node.index + 1)) };
	}
	die('Сервера с таким номером уже нет в подписке.');
}

function schedule(hour, lists) {
	let text = fs.readfile('/etc/crontabs/root') ?? '';
	let rows = filter(split(text, '\n'), row => length(row) && index(row, '# rostelecom-routing') < 0);
	if (hour != '') {
		if (!match(hour, /^(0?[0-9]|1[0-9]|2[0-3])$/)) die('Укажите час от 0 до 23.');
		push(rows, '17 ' + int(hour) + ' * * * /usr/libexec/rpcd/rostelecom call scheduled_strategy </dev/null >/dev/null # rostelecom-routing');
	}
	if (lists)
		push(rows, '43 4 * * * /usr/libexec/rpcd/rostelecom call refresh_saved </dev/null >/dev/null # rostelecom-routing');
	fs.mkdir('/etc/crontabs', 0755);
	save_file('/etc/crontabs/root', join('\n', rows) + '\n');
	check(cmd('/etc/init.d/cron restart'), 'Расписание сохранено. Не удалось перезапустить cron.');
	return { ok: true };
}

function schedule_state() {
	let text = fs.readfile('/etc/crontabs/root') ?? '';
	let hour = match(text, /17 ([0-9]+) \* \* \* [^\n]+# rostelecom-routing/);
	return { hour: hour?.[1] ?? '', lists: index(text, 'call refresh_saved') >= 0 };
}

const methods = {
	state: {},
	import_list: { name: '' },
	catalog: { source: '', refresh: false },
	connect: { settings: {}, link: '' },
	vpn_servers: {},
	vpn_select: { mode: '', index: 0 },
	link_status: {},
	refresh_lists: { settings: {} },
	schedule: { hour: '', lists: false },
	blockcheck: { domain: '' },
	diagnostics: {},
	test_dns: { servers: '', tunnel: false },
	save: { settings: {} },
	strategy_start: { mode: '', auto: false, video: '' },
	strategy_status: {},
	strategy_apply: { name: '' }
};

function dispatch(method, a) {
	switch (method) {
	case 'state':
		let settings = stored();
		delete settings.vpn_node;
		settings.schedule = schedule_state();
		settings.has_subscription = length(fs.readfile('/etc/steer/sub.txt') ?? '') > 0;
		return settings;
	case 'catalog':
		if (a.source != 'splify' && a.source != 'tachyon') die('Неизвестный каталог.');
		return { services: manifest(a.source, a.refresh) };
	case 'connect':
		return connect(a.settings, a.link);
	case 'vpn_servers':
		return vpn_servers();
	case 'vpn_select':
		return select_vpn_server(a.mode, a.index);
	case 'link_status':
		let link_settings = stored();
		let running = !cmd('/etc/init.d/steer running').code;
		let is_warp = link_settings.connection == 'warp';
		let reason = running && is_warp ? warp_status() : null;
		let ok = running && !reason && connection_probe(is_warp ? 'vpn_dns' : 'vpn');
		return { running, ok, reason };
	case 'refresh_lists':
		return save(a.settings, true);
	case 'scheduled_strategy':
		check(cmd('/usr/lib/rostelecom/strategy start quick auto "" 9>&-'), 'Подбор уже выполняется.');
		return { ok: true };
	case 'refresh_saved':
		return save(stored(), true);
	case 'schedule':
		return schedule(a.hour, a.lists);
	case 'blockcheck':
		let host = lc(trim(a.domain ?? ''));
		if (!domain(host)) die('Введите один домен для Blockcheck.');
		check(cmd('/usr/lib/rostelecom/strategy blockcheck ' + quote(host) + ' 9>&-'), 'Не удалось запустить Blockcheck.');
		return { ok: true };
	case 'diagnostics':
		let log = cmd('/usr/bin/tail -c 8192 /tmp/rostelecom-blockcheck.log');
		return { text: log.code ? '' : log.body, running: fs.access('/tmp/rostelecom-strategy.lock/blockcheck') };
	case 'import_list':
		if (a.name != 'ai' && a.name != 'telegram') die('Неизвестный список.');
		return { text: join('\n', lines(download(a.name), false, 5000)) };
	case 'test_dns':
		let rows = dns_rows(a.servers);
		if (a.tunnel && cmd('/etc/init.d/steer running').code)
			die('Сначала сохраните настройки и запустите VPN.');
		let args = map(rows, r => quote(r.url + (r.ips ? '=' + join(',', r.ips) : '')));
		return { result: json(check(cmd('/usr/sbin/steer dns-probe --timeout 4500 --name example.com ' +
		    (a.tunnel ? (stored().connection == 'warp' ? '--out vpn_dns ' : '--out vpn ') : '') + join(' ', args)), 'Проверка DNS не запустилась.')) };
	case 'save':
		return save(a.settings);
	case 'strategy_start':
		let mode = a.mode == 'extended' ? 'extended' : 'quick';
		let video = a.video ?? '';
		if (length(video) && (length(video) > 2500 ||
		    !match(video, /^https:\/\/[a-zA-Z0-9-]+\.googlevideo\.com\/videoplayback\?[^\s]+$/)))
			die('Нужна действующая HTTPS-ссылка googlevideo.com/videoplayback.');
		check(cmd('/usr/lib/rostelecom/strategy start ' + mode + ' ' + (a.auto ? 'auto' : 'compare') +
		    ' ' + quote(video) + ' 9>&-'), 'Не удалось запустить подбор.');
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
		print(sprintf('%J\n', dispatch(ARGV[1], json(fs.stdin.read('all') || '{}') ?? {})));
	}
	catch (e) {
		print(sprintf('%J\n', { error: e.message }));
	}
}
