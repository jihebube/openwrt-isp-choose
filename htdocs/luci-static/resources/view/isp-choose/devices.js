// SPDX-License-Identifier: LicenseRef-MITNC-1.0
'use strict';
'require view';
'require rpc';
'require ui';

var callList = rpc.declare({
	object: 'luci.isp-choose',
	method: 'list'
});

var callSetLine = rpc.declare({
	object: 'luci.isp-choose',
	method: 'set_line',
	params: [ 'mac', 'line', 'expect', 'note_opt' ]
});

var callSetNote = rpc.declare({
	object: 'luci.isp-choose',
	method: 'set_note',
	params: [ 'mac', 'note' ]
});

function notify(type, msg) {
	ui.addNotification(null, E('p', {}, [ String(msg) ]), type);
}

return view.extend({
	// This page has no form submit semantics: a line change is applied
	// immediately through RPC.  Declaring the three handlers as null makes
	// LuCI skip the "Save & Apply / Save / Reset" footer entirely.
	handleSaveApply: null,
	handleSave: null,
	handleReset: null,

	load: function() {
		return callList().catch(function(err) {
			return { lines: [], devices: [], error: String(err) };
		});
	},

	render: function(data) {
		var state = {
			lines: (data && data.lines) ? data.lines : [],
			devices: (data && data.devices) ? data.devices : [],
			error: (data && (data.error)) || ''
		};
		var filter = '';
		var warned = {};
		var tbody = E('tbody');
		var search = E('input', {
			type: 'text',
			'class': 'cbi-input-text isp-choose-search',
			placeholder: _('搜索备注名 / 设备名 / IP / MAC')
		});

		function lineLabel(id) {
			for (var i = 0; i < state.lines.length; i++)
				if (state.lines[i].id === id)
					return state.lines[i].label || state.lines[i].id;
			return id;
		}

		function rank(d) {
			if (d.line)
				return 0;
			if (d.note)
				return 1;
			if (d.online)
				return 2;
			return 3;
		}

		function ipValue(ip) {
			if (!ip)
				return 4294967295;
			var p = String(ip).split('.');
			if (p.length !== 4)
				return 4294967295;
			return (((parseInt(p[0], 10) || 0) << 24) >>> 0) +
				(((parseInt(p[1], 10) || 0) << 16) >>> 0) +
				(((parseInt(p[2], 10) || 0) << 8) >>> 0) +
				(parseInt(p[3], 10) || 0);
		}

		function matches(d) {
			if (!filter)
				return true;
			var q = filter.toLowerCase();
			var hay = [ d.note || '', d.hostname || '', d.ip || '', d.mac || '' ].join(' ').toLowerCase();
			return hay.indexOf(q) >= 0;
		}

		function sortedDevices() {
			return state.devices.filter(matches).sort(function(a, b) {
				var ra = rank(a), rb = rank(b);
				if (ra !== rb)
					return ra - rb;
				var ia = ipValue(a.ip), ib = ipValue(b.ip);
				if (ia !== ib)
					return ia - ib;
				return (a.mac || '').localeCompare(b.mac || '');
			});
		}

		function showNote(td, d) {
			while (td.firstChild)
				td.removeChild(td.firstChild);
			var span = E('span', {
				'class': 'isp-choose-note',
				title: _('点击编辑备注名')
			}, [ String(d.note || '—') ]);
			span.addEventListener('click', function() {
				editNote(td, d);
			});
			td.appendChild(span);
		}

		function editNote(td, d) {
			var old = d.note || '';
			var input = E('input', {
				type: 'text',
				'class': 'cbi-input-text',
				value: old,
				maxlength: 64
			});
			var done = false;

			while (td.firstChild)
				td.removeChild(td.firstChild);
			td.appendChild(input);
			input.focus();
			input.select();

			function finish(save) {
				if (done)
					return;
				done = true;
				if (!save) {
					showNote(td, d);
					return;
				}
				var val = input.value;
				if (val === old) {
					showNote(td, d);
					return;
				}
				input.disabled = true;
				callSetNote(d.mac, val).then(function(res) {
					if (res && res.ok) {
						d.note = res.note || '';
						refresh();
					}
					else {
						showNote(td, d);
						notify('error', (res && res.msg) ? res.msg : _('备注保存失败'));
					}
				}).catch(function(err) {
					showNote(td, d);
					notify('error', String(err));
				});
			}

			input.addEventListener('keydown', function(ev) {
				if (ev.key === 'Enter') {
					ev.preventDefault();
					finish(true);
				}
				else if (ev.key === 'Escape') {
					ev.preventDefault();
					finish(false);
				}
			});
			input.addEventListener('blur', function() {
				finish(true);
			});
		}

		function changeLine(d, sel) {
			var old = d.line || 'none';
			var next = sel.value;
			if (next === old)
				return;

			if (next !== 'none' && d.rand_mac && !warned[d.mac]) {
				warned[d.mac] = 1;
				notify('warning', _('该设备使用随机 MAC（%s）。手机开启私有/随机地址后，换 MAC 会导致选线失效。').replace('%s', d.mac));
			}

			sel.disabled = true;
			callSetLine(d.mac, next, old).then(function(res) {
				if (res && res.ok) {
					d.line = (res.line === 'none') ? '' : res.line;
					var name = (next === 'none') ? _('不钉') : lineLabel(next);
					refresh();
					if (!res.applied) {
						notify('info', res.msg || _('选线未变化'));
						return;
					}
					notify('info', _('已保存：') + (d.note || d.mac) + _(' → ') + name +
						_('。新连接立即生效，已有长连接重连后切换。'));
				}
				else {
					sel.value = old;
					sel.disabled = false;
					notify('error', (res && res.msg) ? res.msg : _('选线保存失败'));
					if (res && res.err === 'conflict')
						reload();
				}
			}).catch(function(err) {
				sel.value = old;
				sel.disabled = false;
				notify('error', String(err));
			});
		}

		function noteCell(d) {
			var td = E('td', {});
			showNote(td, d);
			return td;
		}

		function ipCell(d) {
			var txt = d.ip || '—';
			if (d.ip && d.ip_extra > 0)
				txt += ' (+' + d.ip_extra + ')';
			return E('td', {}, [ String(txt) ]);
		}

		function macCell(d) {
			var td = E('td', {}, [ String(d.mac || '—') ]);
			if (d.rand_mac) {
				td.appendChild(E('span', {
					'class': 'isp-choose-badge',
					title: _('手机开启私有/随机地址后，换 MAC 会导致选线失效')
				}, _('随机MAC')));
			}
			return td;
		}

		function lineCell(d) {
			var opts = [ E('option', { value: 'none' }, _('不钉')) ];
			for (var i = 0; i < state.lines.length; i++)
				opts.push(E('option', { value: state.lines[i].id }, [ String(state.lines[i].label) ]));
			var sel = E('select', { 'class': 'cbi-input-select' }, opts);
			sel.value = d.line || 'none';
			sel.addEventListener('change', function() {
				changeLine(d, sel);
			});
			return E('td', {}, sel);
		}

		function onlineCell(d) {
			return E('td', { 'class': d.online ? 'isp-choose-online' : 'isp-choose-offline-text' },
				[ String(d.online ? _('在线') : _('离线')) ]);
		}

		function renderRow(d) {
			var tr = E('tr', { 'class': d.online ? '' : 'isp-choose-offline' });
			tr.appendChild(noteCell(d));
			tr.appendChild(E('td', {}, [ String(d.hostname || '—') ]));
			tr.appendChild(ipCell(d));
			tr.appendChild(macCell(d));
			tr.appendChild(lineCell(d));
			tr.appendChild(onlineCell(d));
			return tr;
		}

		function refresh() {
			while (tbody.firstChild)
				tbody.removeChild(tbody.firstChild);
			var list = sortedDevices();
			if (!list.length) {
				tbody.appendChild(E('tr', {}, [
					E('td', { colspan: 6, 'class': 'isp-choose-empty' }, _('没有匹配的设备'))
				]));
				return;
			}
			for (var i = 0; i < list.length; i++)
				tbody.appendChild(renderRow(list[i]));
		}

		function reload() {
			return callList().then(function(fresh) {
				if (!fresh)
					return;
				state.lines = fresh.lines || [];
				state.devices = fresh.devices || [];
				state.error = fresh.error || '';
				refresh();
			}).catch(function(err) {
				notify('error', String(err));
			});
		}

		search.addEventListener('input', function(ev) {
			filter = ev.target.value || '';
			refresh();
		});

		if (state.error)
			notify('warning', state.error);
		else if (!state.lines.length)
			notify('warning', _('未检测到可用 WAN 线路，当前只能选择“不钉”。'));

		refresh();

		return E('div', { 'class': 'cbi-map' }, [
			E('style', { type: 'text/css' }, [
				'.isp-choose-table{width:100%;border-collapse:collapse}',
				'.isp-choose-table th,.isp-choose-table td{padding:.4em .5em;text-align:left;vertical-align:middle}',
				'.isp-choose-note{cursor:pointer;border-bottom:1px dashed #999}',
				'.isp-choose-badge{display:inline-block;margin-left:.4em;padding:0 .35em;border-radius:3px;',
				'background:#f0ad4e;color:#111;font-size:85%;cursor:help}',
				'.isp-choose-offline{opacity:.5}',
				'.isp-choose-empty{text-align:center;color:#777;padding:1.2em}',
				'.isp-choose-search{margin-bottom:1em;width:100%;max-width:32em}'
			].join('')),
			E('h2', {}, _('设备选线')),
			E('div', { 'class': 'cbi-map-descr' },
				_('按 MAC 为局域网设备固定 WAN 线路。仅处理 IPv4；新连接立即生效，已有长连接重连后切换。')),
			E('div', { 'class': 'cbi-section' }, [
				search,
				E('table', { 'class': 'table isp-choose-table' }, [
					E('thead', {}, [
						E('tr', { 'class': 'tr table-head' }, [
							E('th', {}, _('备注名')),
							E('th', {}, _('设备名')),
							E('th', {}, _('IP')),
							E('th', {}, _('MAC')),
							E('th', {}, _('当前线路')),
							E('th', {}, _('在线'))
						])
					]),
					tbody
				])
			])
		]);
	}
});
