'use strict';
'require view';
'require rpc';
'require poll';
'require ui';

function endpoint(method, params) {
	const call = rpc.declare({object: 'rostelecom', method, params});
	return (...args) => call(...args).then(reply => {
		if (!reply || reply.error) throw new Error(reply?.error || 'Роутер не ответил.');
		return reply;
	});
}

// LuCI applies this request timeout to the RPCs for this page.
L.env.rpctimeout = Math.max(L.env.rpctimeout ?? 20, 60);

const state = endpoint('state');
const save = endpoint('save', ['settings']);
const connect = endpoint('connect', ['settings', 'link']);
const linkStatus = endpoint('link_status');
const vpnServers = endpoint('vpn_servers');
const vpnSelect = endpoint('vpn_select', ['mode', 'index']);
const catalog = endpoint('catalog', ['source', 'refresh']);
const refreshLists = endpoint('refresh_lists', ['settings']);
const testDNS = endpoint('test_dns', ['servers', 'tunnel']);
const startStrategy = endpoint('strategy_start', ['mode', 'auto', 'video']);
const strategyStatus = endpoint('strategy_status');
const configureSchedule = endpoint('schedule', ['hour', 'lists']);
const startBlockcheck = endpoint('blockcheck', ['domain']);
const diagnostics = endpoint('diagnostics');
const applyStrategy = endpoint('strategy_apply', ['name']);
const routes = { vpn: 'Через VPN', zapret: 'Через Zapret', direct: 'Напрямую' };

function button(text, fn, primary) {
	return E('button', {type:'button', class: primary ? 'rs-button cbi-button cbi-button-action important' : 'rs-button cbi-button',
		click: ui.createHandlerFn(null, () => Promise.resolve().then(fn)
			.catch(error => ui.addNotification(null, E('p', {}, error.message), 'danger')))}, text);
}

function say(node, text, tone) {
	node.className = 'rs-status' + (tone ? ' ' + tone : '');
	node.textContent = text;
}

function field(title, text, rows) {
	const input = E('textarea', {rows: rows || 5, spellcheck: 'false'});
	input.value = text || '';
	return {input, node:E('label', {class:'rs-field'}, [E('span', {}, title), input])};
}

function toggle(title, value) {
	const input = E('input', {type:'checkbox'});
	input.checked = !!value;
	return {input, node:E('label', {class:'rs-toggle'}, [input, title])};
}

function select(options) {
	return E('select', {}, Object.entries(options).map(([v,label]) => E('option', {value:v}, label)));
}

function modal(title, children) {
	ui.showModal(title, [...children, E('div', {class:'right'}, button('Закрыть', () => ui.hideModal()))]);
}

function lines(text) {
	return (text || '').split(/\r?\n/).map(x => x.trim()).filter(Boolean);
}

function labelForTarget(target) {
	if (target === 'cdn') return 'Сервер видео YouTube';
	if (target === 'video') return 'Фрагмент видео YouTube';
	if (target.startsWith('v6:')) return target.slice(3) + ' · IPv6';
	if (target === 'youtube.com') return 'Сайт YouTube';
	return target;
}

return view.extend({
	load() { return state(); },

	render(data) {
		const settings = Object.assign({connection:'subscription', services:{}}, data);
		const schedule = settings.schedule || {};
		delete settings.schedule;
		let subscriptionPresent = !!settings.has_subscription;
		delete settings.has_subscription;
		const active = E('div', {class: 'rs-shell'});
		const note = E('p', {class:'rs-feedback', 'aria-live':'polite'});
		const counters = {};
		let busy = false;

		function updateCounters() {
			Object.keys(routes).forEach(route => {
				if (!counters[route]) return;
				const manual = lines(settings[route]).length;
				const selected = Object.values(settings.services).filter(x => x === route).length;
				counters[route].textContent = manual + ' вручную · ' +
					selected + ' из каталога';
			});
		}

		async function change(patch, send) {
			if (busy) throw new Error('Дождитесь сохранения предыдущего изменения.');
			busy = true;
			const next = Object.assign({}, settings, patch);
			say(note, 'Сохраняем…');
			try {
				await (send || save)(next);
				Object.assign(settings, next);
				updateCounters();
				say(note, 'Сохранено', 'is-ok');
			} catch (error) {
				say(note, error.message, 'is-warn');
				throw error;
			} finally {
				busy = false;
			}
		}

		function editManual(route) {
			const edit = field('По одному домену на строку', settings[route], 8);
			modal(routes[route] + ' · Вручную', [
				edit.node,
				button('Сохранить', async () => {
					await change({[route]: edit.input.value});
					ui.hideModal();
				}, true)
			]);
		}

		function openCatalog(route) {
			const source = select({tachyon:'Tachyon Lists', splify:'Splify2 Lists'});
			const query = E('input', {type:'search', placeholder:'Найти сервис', 'aria-label':'Найти сервис'});
			const body = E('div', {class:'rs-catalog-grid'});
			const result = E('p', {class:'rs-status','aria-live':'polite'});
			let entries = {}, selection = Object.assign({}, settings.services), ticket = 0, page = 0;

			function draw() {
				const term = query.value.toLowerCase().trim();
				const ordered = Object.entries(entries).filter(([id, row]) =>
					(!term || (row.title + ' ' + id).toLowerCase().includes(term)) && (route !== 'zapret' || row.dom || row.srs))
					.sort((a,b) => Number(selection[source.value + '/' + b[0]] === route) -
						Number(selection[source.value + '/' + a[0]] === route));
				const visible = ordered.slice(page * 20, page * 20 + 20);
				body.replaceChildren(...visible.map(([id,row]) => {
					const key = source.value + '/' + id, previous = selection[key];
					const check = toggle(row.title, previous === route);
					check.input.addEventListener('change', () => {
						if (check.input.checked) selection[key] = route;
						else delete selection[key];
						draw();
					});
					return E('div', {class:'rs-service' + (previous === route ? ' is-selected':'')},
						[check.node, previous && previous !== route ?
							E('small', {}, routes[previous] + ' · включение перенесёт сюда') : null]);
				}));
				if (ordered.length > 20) body.append(E('div', {class:'rs-row'}, [
					page ? button('Назад', () => { page--; draw(); }) : null,
					(page + 1) + ' / ' + Math.ceil(ordered.length / 20),
					page * 20 + 20 < ordered.length ? button('Дальше', () => { page++; draw(); }) : null
				]));
				if (!ordered.length) body.append(E('p', {}, 'Сервисы не найдены.'));
			}

			async function load(force) {
				const own = ++ticket;
				say(result, 'Загружаем каталог…');
				try {
					const reply = await catalog(source.value, force);
					if (own !== ticket) return;
					entries = reply.services;
					page = 0;
					draw();
					say(result, '');
				} catch (error) {
					if (own !== ticket) return;
					body.replaceChildren();
					say(result, error.message, 'is-warn');
				}
			}

			source.addEventListener('change', () => load(false));
			query.addEventListener('input', () => { page = 0; draw(); });
			modal(routes[route] + ' · Сервисы', [
				E('div', {class:'rs-row'}, [source, query]), result, body,
				E('p', {}, button('Сохранить выбор', async () => {
					await change({services:selection});
					ui.hideModal();
				}, true))
			]);
			load(false);
		}

		const vpnStatus = E('span', {class:'rs-status'}, 'Нужна проверка');
		const vpnNode = E('p', {class:'rs-count', 'aria-live':'polite'});
		let switching = false;
		let serverActions;

		async function refreshNode() {
			if (serverActions) serverActions.hidden = settings.connection === 'warp' || !subscriptionPresent;
			if (settings.connection === 'warp' || !subscriptionPresent) {
				vpnNode.textContent = '';
				return;
			}
			const result = await vpnServers();
			const chosen = result.nodes.find(node => node.index === result.selected);
			vpnNode.textContent = result.current ? ('Текущий сервер: ' + result.current.name +
				(result.auto ? ' · автоподбор' : ' · ручной выбор')) :
				(chosen ? 'Выбран: ' + chosen.name + ' · туннель ещё не подтвердился' :
					(result.auto ? 'Автоподбор · активный сервер ещё не подтверждён' : 'Выбранный сервер недоступен'));
			return result;
		}

		async function switchNode(mode, index, close) {
			if (switching || busy) throw new Error('Дождитесь окончания переключения.');
			switching = true;
			say(vpnStatus, mode === 'auto' ? 'Включаем автоподбор…' : 'Переключаем сервер…');
			try {
				const result = await vpnSelect(mode, index ?? 0);
				if (close) ui.hideModal();
				if (result.name) vpnNode.textContent = 'Подключаем: ' + result.name;
				await connectionCheck();
			} catch (error) {
				say(vpnStatus, error.message, 'is-warn');
				throw error;
			} finally { switching = false; }
		}

		async function serverDialog() {
			const result = await refreshNode();
			if (!result?.nodes.length) throw new Error('В подписке нет доступного списка серверов.');
			const options = E('select', {'aria-label':'Сервер VPN'},
				result.nodes.map(node => E('option', {value:String(node.index)},
					(node.index + 1) + '. ' + node.name + (node.transport ? ' · ' + node.transport : ''))));
			options.value = String(result.selected ?? result.current?.index ?? result.nodes[0].index);
			modal('Серверы VPN', [
				E('p', {}, result.current ? 'Сейчас подключён: ' + result.current.name : 'Туннель пока не подтвердился.'),
				options,
				E('div', {class:'rs-row'}, [
					button('Выбрать сервер', () => switchNode('pin', Number(options.value), true), true),
					button('Включить автоподбор', () => switchNode('auto', 0, true))
				])
			]);
		}

		async function connectionCheck() {
			say(vpnStatus, 'Проверяем…');
			try {
				const result = await linkStatus();
				say(vpnStatus, result.ok ? 'Подключён' :
					(result.reason || (result.running ? 'Проверка не прошла' : 'Не настроен')), result.ok ? 'is-ok' : 'is-warn');
			} catch (error) { say(vpnStatus, error.message, 'is-warn'); }
			await refreshNode().catch(() => {});
		}

		function openVPN() {
			const type = select({subscription:'VLESS-подписка', warp:'Cloudflare WARP'});
			type.value = settings.connection;
			const url = E('input', {type:'password', placeholder:'https://…', autocomplete:'new-password',
				'aria-label':'Ссылка на подписку'});
			const link = E('label', {class:'rs-field'}, [E('span', {}, 'Ссылка на подписку'), url]);
			const tip = E('p');
			const update = () => {
				link.hidden = type.value === 'warp';
				tip.textContent = type.value === 'warp' ?
					'WARP через MASQUE. Для регистрации нужен доступ в интернет.' :
					(subscriptionPresent ? 'Оставьте поле пустым, чтобы использовать сохранённую подписку.' :
						'Вставьте HTTPS-ссылку на подписку.');
			};
			type.addEventListener('change', update);
			update();
			modal('Подключение VPN', [
				type, link, tip,
				button('Подключить и проверить', async () => {
					await change({connection:type.value}, next => connect(next, url.value));
					if (type.value === 'subscription') subscriptionPresent = true;
					ui.hideModal();
					await connectionCheck();
				}, true)
			]);
		}

		const strategyResult = E('div', {'aria-live':'polite'});
		const zapretStatus = E('span', {class:'rs-status'}, 'Подбор по запросу');
		let checking = false;

		async function updateStrategy() {
			const reply = await strategyStatus();
			checking = !!reply.running;
			const rows = reply.text.trim().split('\n').filter(Boolean).map(line => line.split('\t'));
			const row = name => rows.find(x => x[0] === name);
			const targets = (row('targets')?.[1] || '').trim().split(/\s+/).filter(Boolean);
			const winner = row('best')?.[1];
			const best = winner ? row(winner) : null;
			const current = row('current') || row('baseline');
			const applied = row('applied');
			const rolledBack = row('rollback');
			const completed = !!row('done');
			const tried = rows.filter(x => /^(manager|flowseal)-/.test(x[0])).length;
			if (checking) say(zapretStatus, 'Идёт проверка');
			else if (applied) say(zapretStatus, 'Стратегия применена', 'is-ok');
			else if (rolledBack) say(zapretStatus, 'Возвращена прежняя стратегия', 'is-warn');
			else say(zapretStatus, 'Подбор по запросу');
			const cell = (r, i) => r ? (r[3]?.[i] === '1' ? 'Да' : 'Нет') : '—';
			const content = [];
			if (checking) content.push(E('p', {}, 'Проверено стратегий: ' + tried + '. Страницу можно закрыть.'));
			else if (completed && !best) content.push(E('p', {}, 'Устойчивого улучшения не найдено.'));
			else if (rows.length && !completed) content.push(E('p', {}, 'Проверка прервалась. Проверьте подключение и повторите.'));
			if (targets.length && current) content.push(E('table', {class:'table'}, [
				E('tr', {class:'tr'}, ['Проверка', 'Текущая', 'Лучшая'].map(x => E('th', {class:'th'}, x))),
				...targets.map((x,i) => E('tr', {class:'tr'}, [labelForTarget(x), cell(current,i), cell(best,i)]
					.map(v => E('td', {class:'td'}, v))))
			]));
			if (best && !checking && !applied && !rolledBack) content.push(button('Применить ' + winner,
				async () => { await applyStrategy(winner); await updateStrategy(); }, true));
			strategyResult.replaceChildren(...content);
		}

		async function beginStrategy(mode, auto, video) {
			if (checking) throw new Error('Подбор уже выполняется.');
			await startStrategy(mode, auto, video || '');
			await updateStrategy();
		}
		poll.add(() => checking ? updateStrategy().catch(() => {}) : Promise.resolve(), 5);
		updateStrategy().catch(() => {});

		const isAdvanced = location.pathname.includes('/admin/system/rostelecom');
		if (isAdvanced) {
			const warp6 = toggle('IPv6 через WARP', settings.warp_ipv6 !== false);
			const dailyLists = toggle('Проверять списки каждый день', schedule.lists);
			const hour = E('input', {type:'number', min:0, max:23, placeholder:'Выкл.', 'aria-label':'Час автоподбора'});
			hour.value = schedule.hour || '';
			const testDomain = E('input', {type:'text', placeholder:'example.com', 'aria-label':'Домен Blockcheck'});
			const diagnosticLog = E('pre', {style:'white-space:pre-wrap;max-height:24em;overflow:auto'});
			let diagnosing = false;
			async function readDiagnostic() {
				const result = await diagnostics();
				diagnosing = !!result.running;
				diagnosticLog.textContent = result.text || (diagnosing ? 'Проверяем…' : 'Журнал пуст.');
			}
			poll.add(() => diagnosing ? readDiagnostic().catch(() => {}) : Promise.resolve(), 6);
			const vpnDNS = field('Серверы VPN · один на строку', settings.vpn_dns);
			const zapretDNS = field('Шифрованные серверы Zapret · один на строку', settings.zapret_dns);
			const tunnel = toggle('DNS через VPN', settings.dns_through_vpn);
			const geoip = toggle('GeoIP RU напрямую', settings.geoip);
			const vpnIPs = field('IP и подсети через VPN', settings.vpn_cidrs);
			const directIPs = field('IP и подсети напрямую', settings.direct_cidrs);
			const video = E('input', {type:'url', placeholder:'HTTPS-ссылка googlevideo.com/videoplayback',
				'aria-label':'Ссылка на видеопоток'});
			const dnsResults = E('div', {'aria-live':'polite'});
			function dnsCheck(text, via) {
				return testDNS(text, via).then(reply => {
					dnsResults.replaceChildren(...(reply.result.results || []).map(x => E('p', {},
						x.url + ' · ' + (x.ok ? x.ms + ' мс' : (x.error || 'нет ответа')))));
				});
			}
			active.append(
				E('div', {class:'rs-heading'}, [E('h2', {}, 'Расширенные настройки маршрутизации'),
					E('a', {href:L.url('admin/services/rostelecom')}, 'К трём карточкам')]),
				E('section', {class:'rs-card'}, [E('h3', {}, 'VPN и DNS'),
					tunnel.node, warp6.node, vpnDNS.node, button('Проверить DNS VPN', () => dnsCheck(vpnDNS.input.value,tunnel.input.checked)),
					zapretDNS.node, button('Проверить DNS Zapret', () => dnsCheck(zapretDNS.input.value,false)), dnsResults]),
				E('section', {class:'rs-card'}, [E('h3', {}, 'Списки и GeoIP'), vpnIPs.node, directIPs.node, geoip.node,
					button('Обновить выбранные списки', () => change({}, refreshLists))]),
				E('section', {class:'rs-card'}, [E('h3', {}, 'Zapret'), E('p', {}, 'Для проверки фрагмента видео можно вставить действующую ссылку на поток.'),
					video, E('div', {class:'rs-row'}, [
						button('Сравнить стратегии', () => beginStrategy('extended', false)),
						button('Проверить и применить', () => beginStrategy('extended', true,video.value))]), strategyResult,
					E('details', {}, [E('summary', {}, 'Blockcheck'), testDomain,
						button('Запустить Blockcheck', async () => { await startBlockcheck(testDomain.value.trim()); await readDiagnostic(); }),
						button('Показать журнал', readDiagnostic), diagnosticLog])]),
				E('section', {class:'rs-card'}, [E('h3', {}, 'Расписание'), dailyLists.node,
					E('label', {}, ['Час ночного подбора стратегии ', hour]),
					E('p', {}, 'Пустое поле отключает ночной подбор. Время берётся с роутера.'),
					button('Сохранить расписание', async () => { await configureSchedule(hour.value, dailyLists.input.checked); say(note, 'Расписание сохранено', 'is-ok'); })]),
				button('Сохранить настройки', () => change({
					vpn_dns:vpnDNS.input.value, zapret_dns:zapretDNS.input.value,
					dns_through_vpn:tunnel.input.checked, warp_ipv6:warp6.input.checked, geoip:geoip.input.checked,
					vpn_cidrs:vpnIPs.input.value, direct_cidrs:directIPs.input.value
				}), true), note
			);
		} else {
			const domain = E('input', {type:'text', placeholder:'example.com', 'aria-label':'Домен'});
			const route = select(routes);
			serverActions = E('div', {class:'rs-row'}, [
				button('Серверы', serverDialog),
				button('Следующий сервер', () => switchNode('next'))
			]);
			serverActions.hidden = settings.connection === 'warp' || !subscriptionPresent;
			const actions = {
				vpn: [button('Подключение', openVPN, true), button('Проверить', connectionCheck)],
				zapret: [button('Подобрать и применить', () => beginStrategy('quick', true), true)],
				direct: []
			};
			const cards = Object.entries(routes).map(([key,title]) => {
				counters[key] = E('p', {class:'rs-count'});
				return E('section', {class:'rs-card'}, [
					E('h3', {}, title), key === 'vpn' ? vpnStatus : key === 'zapret' ? zapretStatus :
						E('span', {class:'rs-status is-ok'}, 'DNS провайдера'), counters[key],
					E('div', {class:'rs-row'}, actions[key]),
					key === 'vpn' ? E('div', {}, [vpnNode, serverActions]) : null,
					E('div', {class:'rs-row'}, [button('Вручную', () => editManual(key)), button('Из каталога', () => openCatalog(key))])
				]);
			});
			active.append(E('div', {class:'rs-heading'}, [E('h2', {}, 'Умная маршрутизация'),
					E('a', {href:L.url('admin/system/rostelecom')}, 'Расширенные настройки')]),
				E('form', {class:'rs-add', submit:async ev => {
					ev.preventDefault();
					const name = domain.value.trim().toLowerCase();
					if (!name) return;
					const patch = {};
					Object.keys(routes).forEach(key => {
						const list = lines(settings[key]).filter(item => item.toLowerCase() !== name);
						if (key === route.value) list.push(name);
						patch[key] = list.join('\n');
					});
					try { await change(patch); domain.value = ''; say(note, name + ' · ' + routes[route.value], 'is-ok'); }
					catch (error) { say(note, error.message, 'is-warn'); }
				}}, [E('strong', {}, 'Добавить сайт'), domain, route,
					E('button', {class:'rs-button cbi-button cbi-button-action important',type:'submit'}, 'Добавить')]),
				note, E('div', {class:'rs-grid'}, cards),
				E('section', {class:'rs-card'}, [E('h3', {}, 'Подбор стратегии Zapret'), strategyResult]));
			updateCounters();
			if (subscriptionPresent || settings.connection === 'warp') connectionCheck();
		}

		return E('div', {}, [E('link', {rel:'stylesheet', href:L.resource('rostelecom/routing.css')}), active]);
	},
	handleSaveApply: null, handleSave: null, handleReset: null
});
