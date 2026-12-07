'use strict';
'require view';
'require rpc';
'require poll';
'require ui';

const callState = rpc.declare({ object: 'rostelecom', method: 'state' });
const callSave = rpc.declare({ object: 'rostelecom', method: 'save', params: ['settings'] });
const callImport = rpc.declare({ object: 'rostelecom', method: 'import_list', params: ['name'] });
const callTestDNS = rpc.declare({ object: 'rostelecom', method: 'test_dns', params: ['servers', 'tunnel'] });
const callStartStrategy = rpc.declare({ object: 'rostelecom', method: 'strategy_start' });
const callStatusStrategy = rpc.declare({ object: 'rostelecom', method: 'strategy_status' });
const callApplyStrategy = rpc.declare({ object: 'rostelecom', method: 'strategy_apply', params: ['name'] });

function check(reply) {
	if (reply.error)
		throw new Error(reply.error);
	return reply;
}

function notify(message, error) {
	ui.addNotification(null, E('p', {}, message), error ? 'danger' : 'info');
}

function action(text, handler, primary) {
	return E('button', {
		type: 'button', class: 'cbi-button ' + (primary ? 'cbi-button-apply' : 'cbi-button-action'),
		click: ui.createHandlerFn(null, function() {
			return Promise.resolve().then(handler)
				.catch(error => notify(error.message || String(error), true));
		})
	}, text);
}

function checkbox(label, checked) {
	const input = E('input', { type: 'checkbox' });
	input.checked = !!checked;
	return [input, E('label', {}, [input, ' ' + label])];
}

function textarea(label, value, rows) {
	const input = E('textarea', { rows: rows || 4, spellcheck: 'false', style: 'width:100%;max-width:48rem' });
	input.value = value || '';
	return [input, E('label', {}, [E('strong', {}, label), E('br'), input])];
}

return view.extend({
	load: function() {
		return callState().then(check);
	},

	render: function(state) {
		const [vpn, vpnRow] = textarea('Через VPN', state.vpn);
		const [direct, directRow] = textarea('Напрямую', state.direct);
		const [zapret, zapretRow] = textarea('Через Zapret', state.zapret);
		const [vpnDns, vpnDnsRow] = textarea('Серверы для доменов VPN', state.vpn_dns, 3);
		const [zapretDns, zapretDnsRow] = textarea('Серверы для доменов Zapret', state.zapret_dns, 3);
		const [tunnel, tunnelRow] = checkbox('DNS для доменов VPN через туннель', state.dns_through_vpn);
		const [vpnCidrs, vpnCidrsRow] = textarea('Подсети через VPN', state.vpn_cidrs);
		const [directCidrs, directCidrsRow] = textarea('Подсети напрямую', state.direct_cidrs);
		const [geoip, geoipRow] = checkbox('Направлять российские IP напрямую по GeoIP RU', state.geoip);
		const strategyStatus = E('div', { 'aria-live': 'polite' });
		const dnsStatus = E('pre', { 'aria-live': 'polite', style: 'white-space:pre-wrap' });

		function importList(name) {
			return callImport(name).then(check).then(reply => {
				vpn.value = Array.from(new Set((vpn.value.trim() + '\n' + reply.text).trim().split(/\r?\n/))).join('\n');
				notify('Список добавлен. Нажмите «Сохранить».');
			});
		}

		function testDns(input, via) {
			return callTestDNS(input.value, via).then(check).then(reply => {
				const data = reply.result;
				let rows = Array.isArray(data) ? data : (data && (data.servers || data.results));
				if (!Array.isArray(rows))
					rows = [];
				dnsStatus.textContent = rows.length ? rows.map(row =>
					(row.url || row.server || '') + ' — ' +
					(row.ok ? 'отвечает, ' + row.ms + ' мс' : (row.error || 'нет ответа'))).join('\n') :
					JSON.stringify(data, null, 2);
			});
		}

		function refresh() {
			return callStatusStrategy().then(check).then(reply => {
				const rows = reply.text.trim().split('\n').filter(Boolean).map(line => line.split('\t'));
				const baseline = rows.find(row => row[0] === 'baseline');
				const current = rows.find(row => row[0] === 'current');
				const targets = rows.find(row => row[0] === 'targets');
				const threshold = Math.max(Number(baseline && baseline[1]), Number(current && current[1]) || 0);
				const complete = rows.some(row => row[0] === 'done');
				let best = rows.filter(row => row[0].startsWith('manager-') || row[0].startsWith('flowseal-'))
					.sort((a, b) => Number(b[1]) - Number(a[1]));
				let children = [];
				if (reply.running)
					children.push(E('p', {}, 'Идёт проверка. Временно приостановлена текущая стратегия Zapret.'));
				else if (rows.length && !complete)
					children.push(E('p', {}, 'Проверка прервана либо в списке Zapret нет доменов.'));
				if (targets)
					children.push(E('p', {}, 'Сайты: ' + targets[1]));
				if (current)
					children.push(E('p', {}, 'Текущая стратегия: ' + current[1] + ' из ' + current[2]));
				if (baseline)
					children.push(E('p', {}, 'Без стратегии: ' + baseline[1] + ' из ' + baseline[2]));
				if (best.length) {
					children.push(E('ul', {}, best.map(row =>
						E('li', {}, row[0] + ' — ' + row[1] + ' из ' + row[2]))));
					if (complete && !reply.running && baseline && Number(best[0][1]) > threshold)
						children.push(action('Применить лучшую (' + best[0][0] + ')', () =>
							callApplyStrategy(best[0][0]).then(check).then(() => notify('Стратегия применена.'))));
					else if (complete && !reply.running)
						children.push(E('p', {}, 'Подходящего улучшения нет. Текущая стратегия сохранена.'));
				}
				strategyStatus.replaceChildren(...children);
			});
		}

		poll.add(refresh, 5);
		refresh().catch(error => notify(error.message || String(error), true));

		return E('div', {}, [
			E('h2', {}, 'Умная маршрутизация'),
			E('section', { class: 'cbi-section' }, [
				E('h3', {}, 'Куда идут сайты'),
				E('p', {}, 'Вставьте по одному домену на строку. «Напрямую» имеет приоритет над VPN.'),
				E('p', {}, vpnRow),
				E('p', {}, [action('Добавить ИИ', () => importList('ai')), ' ',
					action('Добавить Telegram', () => importList('telegram'))]),
				E('p', {}, directRow),
				E('p', {}, zapretRow),
				E('details', {}, [E('summary', {}, 'IP-адреса и GeoIP'),
					E('p', {}, 'Поддерживаются IPv4, IPv6 и CIDR. Добавляйте по одной записи на строку.'),
					E('p', {}, vpnCidrsRow), E('p', {}, directCidrsRow), E('p', {}, geoipRow)]),
				E('p', {}, [E('a', { href: L.url('admin/services/splify2') }, 'Настроить подписку VPN')])
			]),
			E('section', { class: 'cbi-section' }, [
				E('h3', {}, 'DNS'),
				E('p', {}, tunnelRow),
				E('details', {}, [
					E('summary', {}, 'Свои DNS и проверка'),
					E('p', {}, 'Один адрес на строку. Первый сервер основной, остальные запасные.'),
					E('p', {}, vpnDnsRow),
					action('Проверить DNS для VPN', () => testDns(vpnDns, tunnel.checked)),
					E('p', {}, zapretDnsRow),
					action('Проверить DNS для Zapret', () => testDns(zapretDns, false)),
					dnsStatus
				]),
				action('Сохранить', () => callSave({
					vpn: vpn.value, direct: direct.value, zapret: zapret.value,
					vpn_dns: vpnDns.value, zapret_dns: zapretDns.value,
					dns_through_vpn: tunnel.checked, geoip: geoip.checked,
					vpn_cidrs: vpnCidrs.value, direct_cidrs: directCidrs.value
				}).then(check).then(() => notify('Настройки применены.')), true)
			]),
			E('section', { class: 'cbi-section' }, [
				E('h3', {}, 'Стратегия Zapret'),
				E('p', {}, 'Сохраните список сайтов перед подбором. Проверяются первые три сайта по HTTPS через TCP. Применение заменяет текущую стратегию nfqws.'),
				action('Подобрать стратегию', () => callStartStrategy().then(check).then(refresh), true),
				strategyStatus
			])
		]);
	},
	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
