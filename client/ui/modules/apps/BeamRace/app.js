// BeamRace UI app: clock and Start for the selected route, the race's standings; a route overview over almost the whole
// screen (map, description, scoreboard with replays) and a page for saving the GPS route. Lua side: lua/ge/extensions/beamrace.lua (M.ui; hooks BeamRaceState / BeamRaceClock).
angular.module('beamng.apps')
.directive('beamRace', [function () {
  var FADE = 20 / 3.6, BACK = 15 / 3.6   // m/s: fades out above, back below (apart: no flicker)
  var CSS =
    '.br-app{width:100%;height:100%;box-sizing:border-box;display:flex;flex-direction:column;gap:6px;padding:10px;border-radius:10px;background:rgba(18,20,24,.82);color:#fff;font-family:"Noto Sans",sans-serif;overflow:hidden}' +
    '.br-app .br-page{display:flex;flex-direction:column;gap:6px;height:100%;min-height:0}' +
    '.br-app .br-head{display:flex;justify-content:space-between;align-items:center;gap:10px}' +
    '.br-app a{font-size:13px;color:#ff9a4d;cursor:pointer;padding:2px 0}' +
    '.br-app a:hover{text-decoration:underline}' +
    '.br-app .br-status{font-size:11px;letter-spacing:.08em;text-transform:uppercase;text-align:center;opacity:.6}' +
    '.br-app .br-time{font-size:40px;line-height:1.1;font-weight:700;text-align:center;font-variant-numeric:tabular-nums}' +
    '.br-app .br-times{display:flex;justify-content:space-around;font-size:13px;font-variant-numeric:tabular-nums}' +
    '.br-app .br-times span{opacity:.55;margin-right:5px}' +
    '.br-app .br-record b{color:#ffc53d}' +
    '.br-app .br-list{flex:1;min-height:0;overflow-y:auto}' +
    '.br-app .br-standing{display:flex;gap:8px;font-size:13px;font-variant-numeric:tabular-nums;padding:1px 4px}' +
    '.br-app .br-buttons{display:flex;gap:6px}' +
    '.br-app .br-row{display:flex;gap:6px;margin-bottom:6px}' +
    '.br-app .br-tabs{display:flex;gap:14px}' +
    '.br-app .br-tabs a{opacity:.55;cursor:pointer;padding-bottom:2px}' +
    '.br-app .br-tabs a.br-on{opacity:1;border-bottom:2px solid #f80}' +
    '.br-app button{all:unset;box-sizing:border-box;flex:1;min-width:0;min-height:44px;padding:4px 10px;border-radius:8px;text-align:center;font-size:14px;font-weight:600;cursor:pointer;background:rgba(255,255,255,.12)}' +
    '.br-app button:hover{background:rgba(255,255,255,.24)}' +
    '.br-app button:active{transform:translateY(1px)}' +
    '.br-app button[disabled]{opacity:.4;cursor:default}' +
    '.br-app button.br-go{flex:2.4;background:#ff6600;font-size:18px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}' +
    '.br-app button.br-go:hover{background:#ff8432}' +
    '.br-app button.br-red{background:rgba(200,60,60,.75)}' +
    '.br-app button.br-name{display:flex;justify-content:space-between;align-items:center;gap:8px;text-align:left}' +
    '.br-app button.br-picked{box-shadow:inset 0 0 0 2px #ff6600}' +
    '.br-app button.br-del{flex:none;min-width:44px}' +
    '.br-app .br-opt{display:flex;align-items:center;gap:6px;margin:4px 0 8px;font-size:13px;cursor:pointer}' +
    '.br-app .br-opt input{width:18px;height:18px;margin:0;accent-color:#f80}' +
    '.br-app .br-opts{display:flex;gap:24px;padding:8px 2px 0;border-top:1px solid rgba(255,255,255,.12)}' +
    '.br-app small{opacity:.6;font-weight:400;white-space:nowrap}' +
    '.br-app.br-over{position:fixed;left:5vw;top:5vh;width:90vw;height:90vh;flex-direction:row;gap:14px;padding:14px;z-index:10000;pointer-events:auto;background:rgba(18,20,24,.96)}' +
    '.br-app .br-side{width:320px;flex:none;display:flex;flex-direction:column;gap:8px;min-height:0}' +
    '.br-app .br-main{flex:1;min-width:0;display:flex;flex-direction:column;gap:8px;min-height:0}' +
    '.br-app .br-cut{overflow:hidden;text-overflow:ellipsis;white-space:nowrap}' +
    '.br-app button.br-x{flex:none;min-width:44px}' +
    '.br-app .br-map{flex:1;min-height:0;position:relative;overflow:hidden;border-radius:8px;background:#2b3038}' +
    '.br-app .br-map img{position:absolute}' +
    '.br-app .br-map svg{position:absolute;left:0;top:0;width:100%;height:100%}' +
    '.br-app .br-credit{position:absolute;right:0;bottom:0;padding:1px 6px;font-size:10px;background:rgba(0,0,0,.6)}' +
    '.br-app .br-info{display:flex;gap:14px;height:28%;flex:none;min-height:0}' +
    '.br-app .br-col{flex:1;min-width:0;display:flex;flex-direction:column;gap:6px;min-height:0}' +
    '.br-app .br-desc{white-space:pre-wrap;font-size:14px}' +
    '.br-app textarea{all:unset;box-sizing:border-box;flex:1;min-height:0;width:100%;padding:8px 10px;border-radius:8px;background:rgba(255,255,255,.12);font-size:14px;white-space:pre-wrap;overflow-y:auto;cursor:text}' +
    '.br-app .br-top{display:flex;align-items:center;gap:8px;font-size:14px;font-variant-numeric:tabular-nums;margin-bottom:4px}' +
    '.br-app .br-top button{flex:none;min-width:44px;min-height:36px}' +
    '.br-app input[type=text],.br-app input[type=number]{all:unset;box-sizing:border-box;width:100%;min-height:44px;padding:8px 10px;border-radius:8px;background:rgba(255,255,255,.12);font-size:16px;cursor:text}' +
    // (driving: all of it fades out; in a race the clock stays, without the box)
    '.br-app,.br-app .br-page>*{transition:opacity .5s,background-color .5s}' +
    '.br-app.br-fast,.br-app.br-fast .br-page>*{transition-duration:2s}' +
    '.br-app.br-fast{opacity:0;pointer-events:none}' +
    '.br-app.br-fast.br-run{opacity:1;background:transparent}' +
    '.br-app.br-fast.br-run .br-page>:not(.br-time){opacity:0}' +
    '.br-app.br-fast .br-time{text-shadow:0 0 6px #000}'
  return {
    restrict: 'E',
    replace: true,
    template:
      '<div class="br-app" ng-class="{\'br-fast\': fast, \'br-run\': s.state === \'running\'}"><style>' + CSS + '</style>' +
        '<div class="br-page" ng-if="view === \'main\'">' +
          '<div class="br-head"><a ng-click="open(\'save\')">Save route</a><span style="flex:1"></span>' +
            '<a ng-click="ui(\'ghost\')" title="the record run\'s real car, a box, or none">Ghost: {{ s.mode }}</a>' +
            '<a ng-click="open(\'routes\')">Routes</a></div>' +
          '<div class="br-status">{{ status() }}</div>' +
          '<div class="br-time">{{ fmt(s.state === \'running\' ? c.t : s.finished || 0) }}</div>' +
          '<div class="br-times"><div><span>Last</span><b>{{ fmt(s.last) }}</b></div>' +
            '<div class="br-record"><span>Record</span><b>{{ fmt(picked().best.t) }} {{ picked().best.by }}</b></div></div>' +
          '<div class="br-list">' +
            '<div class="br-standing" ng-repeat="e in s.race.standings" ng-style="e.name == s.me && {color:\'#8cf\'}">' +
              '<span>{{ $index + 1 }}.</span><span style="flex:1">{{ e.name }}</span>' +
              '<span ng-if="e.best != null">{{ fmt(e.best) }}</span>' +
              '<span ng-if="e.best == null && e.run">CP {{ e.cp }}/{{ s.race.cps + 1 }} {{ fmt(e.t) }}</span>' +
              '<span ng-if="e.best == null && !e.run" style="opacity:.5">-</span>' +
            '</div>' +
          '</div>' +
          '<div class="br-buttons">' +
            '<button ng-if="s.selected" ng-click="ui(\'teleport\', s.selected)" ng-disabled="held()" title="to the spawn point, facing the start line">Teleport</button>' +
            '<button class="br-red" ng-if="s.race" ng-click="ui(\'stop\')">End race</button>' +
            '<button class="br-red" ng-if="s.replay && !s.race" ng-click="ui(\'stop\')">End replay</button>' +
            '<button class="br-go" ng-if="s.selected && !picked().old" ng-click="ui(\'start\', s.selected)" title="everyone lines up; a race on starts anew">START {{ title(s.selected) }}</button>' +
            '<button class="br-go" ng-if="!s.selected || picked().old" ng-click="open(\'routes\')">Pick a route</button>' +
          '</div>' +
        '</div>' +

        '<div class="br-page" ng-if="view === \'save\'">' +
          '<div class="br-status">Save GPS route</div>' +
          '<input type="text" maxlength="24" placeholder="name (letters, digits, - _)" ng-model="f.name" ng-change="clean()" ng-focus="typing(true)" ng-blur="typing(false)" ng-keydown="key($event)">' +
          '<div class="br-list" style="font-size:12px;opacity:.7">Plan it on the BeamNG.Earth map first: stop 1 = spawn point, stop 2 = start line, more stops = checkpoints, destination = finish. Save before driving there.</div>' +
          '<div class="br-status" ng-if="sure">A route of that name exists: its times are lost</div>' +
          '<div class="br-buttons"><button ng-click="open(\'main\')">Cancel</button>' +
            '<button class="br-go" ng-click="save()" ng-disabled="!f.name">{{ sure ? \'Overwrite\' : \'Save\' }}</button></div>' +
        '</div>' +
        // the route overview, almost the whole screen (moved to the body in link: the app's own box is small)
        '<div class="br-over-wrap" ng-show="over">' +
          '<div class="br-app br-over">' +
            '<div class="br-side">' +
              '<div class="br-tabs"><a ng-repeat="t in tabs" ng-class="{\'br-on\': tab === t[0]}" ng-click="setTab(t[0])">{{ t[1] }}</a></div>' +
              '<div class="br-list" ng-if="tab === \'gen\'">' +
                '<div class="br-row"><button ng-class="{\'br-picked\': !g.loop}" ng-click="g.loop = false">A → B</button>' +
                  '<button ng-class="{\'br-picked\': g.loop}" ng-click="g.loop = true">Circuit</button></div>' +
                '<div class="br-status" style="text-align:left">Length (km)</div>' +
                '<input type="number" min="1" max="300" step="1" ng-model="g.km" ng-focus="typing(true)" ng-blur="typing(false)">' +
                '<label class="br-opt"><input type="checkbox" ng-model="g.main"> Main roads only</label>' +
                '<div class="br-buttons"><button class="br-go" ng-click="generate()" ng-disabled="draft.busy || held() || s.race || s.replay">{{ draft.busy ? \'Generating…\' : draft.line ? \'Generate another\' : \'Generate\' }}</button></div>' +
                '<div class="br-status" style="margin-top:6px">{{ draft.text }}</div>' +
                '<div style="font-size:12px;opacity:.7;margin-top:6px">Starts at your car (a circuit where its loop begins), the way it faces. The route becomes your GPS route: save it under a name, or generate another.</div>' +
              '</div>' +
              '<div class="br-list" ng-if="tab !== \'gen\'">' +
                '<div class="br-status" ng-if="!(s.routes | filter:inTab).length">no routes here yet</div>' +
                '<div class="br-row" ng-repeat="r in s.routes | filter:inTab">' +
                  '<button class="br-name" ng-class="{\'br-picked\': r.name === shown}" ng-click="show(r.name)">' +
                    '<span class="br-cut">{{ r.title || r.name }}</span>' +
                    '<small ng-if="!r.old">{{ km(r) }}{{ r.best ? fmt(r.best.t) + \' \' + r.best.by : \'no time yet\' }}</small>' +
                    '<small ng-if="r.old">old: save it again</small>' +
                  '</button>' +
                '</div>' +
              '</div>' +
              '<div class="br-status" ng-if="shared.error">{{ shared.error }}</div>' +
              '<div class="br-status" ng-if="shared.copied">{{ shared.copied }} copied to the clipboard</div>' +
              '<div class="br-status" ng-if="shared.name">{{ shared.name }} · {{ shared.km ? shared.km.toFixed(1) + \' km · \' : \'\' }}{{ shared.cps }} CP</div>' +
              '<div class="br-buttons" style="flex:none" ng-if="tab !== \'gen\'">' +
                '<button ng-if="!shared.name" ng-click="ui(\'paste\')" title="an exported route from the clipboard">Import from clipboard</button>' +
                '<button ng-if="shared.name" ng-click="shared = {}">Cancel</button>' +
                '<button class="br-go" ng-if="shared.name" ng-click="ui(\'import\'); setTab(\'user\')">Import</button>' +
              '</div>' +
            '</div>' +
            '<div class="br-main">' +
              '<div class="br-head"><b class="br-cut" style="font-size:20px">{{ d().title || d().name || \'No route\' }}</b>' +
                '<span style="flex:1"></span><small ng-if="d().name || d().cps">{{ km(d()) }}{{ d().cps }} CP<span ng-if="d().by"> · by {{ d().by }}</span></small>' +
                '<button class="br-x" ng-click="close()" title="close (Esc)">✕</button></div>' +
              '<div class="br-map">' +
                '<img ng-repeat="t in map.tiles track by t.key" ng-if="t.src" ng-src="{{ t.src }}" ng-style="t.style">' +
                '<svg ng-if="map.line">' +
                  '<polyline ng-attr-points="{{ map.line }}" fill="none" stroke="#000" stroke-opacity=".5" stroke-width="7" stroke-linejoin="round" stroke-linecap="round"/>' +
                  '<polyline ng-attr-points="{{ map.line }}" fill="none" stroke="#ff6600" stroke-width="4" stroke-linejoin="round" stroke-linecap="round"/>' +
                  '<circle ng-repeat="m in map.marks track by $index" ng-attr-cx="{{ m.x }}" ng-attr-cy="{{ m.y }}" ng-attr-r="{{ m.r }}" ng-attr-fill="{{ m.fill }}" stroke="#000" stroke-width="1.5"/>' +
                '</svg>' +
                '<div class="br-credit">Map: EOX IT Services GmbH (maps.eox.at), data © OpenStreetMap contributors and others</div>' +
              '</div>' +
              '<div class="br-buttons" style="flex:none" ng-if="tab === \'gen\' && draft.line && !draft.busy">' +
                '<input type="text" maxlength="24" placeholder="name (letters, digits, - _)" ng-model="f.name" ng-change="clean()" ng-focus="typing(true)" ng-blur="typing(false)" ng-keydown="$event.which === 13 && saveGen()" style="flex:1;width:auto">' +
                '<button class="br-go" style="flex:none;min-width:160px" ng-click="saveGen()" ng-disabled="!f.name">{{ sure ? \'Overwrite\' : \'Save\' }}</button>' +
              '</div>' +
              '<div class="br-status" ng-if="tab === \'gen\' && sure">A route of that name exists: its times are lost</div>' +
              '<div class="br-info" ng-if="tab !== \'gen\'">' +
                '<div class="br-col">' +
                  '<textarea ng-if="info.mine" maxlength="500" placeholder="describe this route" ng-model="f.desc" ng-focus="typing(true)" ng-blur="typing(false)"></textarea>' +
                  '<button ng-if="info.mine && f.desc !== info.desc" ng-click="saveDesc()" style="flex:none">Save description</button>' +
                  '<div class="br-list br-desc" ng-if="!info.mine">{{ info.desc || \'no description\' }}</div>' +
                '</div>' +
                '<div class="br-col">' +
                  '<div class="br-list">' +
                    '<div class="br-status" ng-if="!d().top.length">no times yet</div>' +
                    '<div class="br-top" ng-repeat="e in d().top">' +
                      '<span style="opacity:.6">{{ $index + 1 }}.</span><b>{{ fmt(e.t) }}</b>' +
                      '<span class="br-cut" style="flex:1">{{ e.by }}</span>' +
                      '<small>{{ day(e.date) }}</small>' +
                      '<button ng-click="ui(\'replay\', d().name + \' \' + ($index + 1))" ng-disabled="s.race || s.replay || held()" title="replay this run: script AI drives it in its car (everyone watching, with the option below)">▶</button>' +
                    '</div>' +
                  '</div>' +
                '</div>' +
              '</div>' +
              '<div class="br-opts">' +
                '<label class="br-opt"><input type="checkbox" ng-checked="s.flags" ng-click="ui(\'flags\')"> Flags as checkpoints</label>' +
                '<label class="br-opt"><input type="checkbox" ng-checked="s.everyone" ng-click="ui(\'everyone\')"> Replays for everyone</label>' +
              '</div>' +
              '<div class="br-buttons" ng-if="d().name">' +
                '<button class="br-red" style="flex:.5" ng-if="!d().kind" ng-click="del(d().name)">{{ sure === d().name ? \'Really delete?\' : \'Delete\' }}</button>' +
                '<button ng-if="!d().kind" ng-click="ui(\'export\', d().name)" ng-disabled="d().old" title="copy the route as a string">Export</button>' +
                '<button ng-click="ui(\'teleport\', d().name); close()" ng-disabled="d().old || held()">Teleport</button>' +
                '<button ng-click="pick(d().name)" ng-disabled="d().old">Pick</button>' +
                '<button class="br-go" ng-click="ui(\'start\', d().name); close()" ng-disabled="d().old">START</button>' +
              '</div>' +
            '</div>' +
          '</div>' +
        '</div>' +
      '</div>',
    link: function (scope, element) {
      'use strict'
      scope.s = { routes: [], race: null, mode: 'car', me: '', state: 'idle' }
      scope.c = { t: 0, cp: 0, n: 0 }
      scope.f = { name: '', desc: '' }
      scope.over = false
      scope.info = {}
      scope.shared = {}
      scope.map = { tiles: [] }
      scope.view = 'main'
      scope.sure = null

      // the overview lives on the body (the app's box clips and places its children)
      var wrap = element[0].querySelector('.br-over-wrap')
      document.body.appendChild(wrap)
      function lua (cmd, arg) {
        bngApi.engineLua('if beamrace then beamrace.ui(' + bngApi.serializeToLua(cmd) + ', ' +
          bngApi.serializeToLua(arg || '') + ') end')
      }
      scope.ui = lua
      // (while typing, the keys must not drive the car)
      scope.typing = function (on) { bngApi.engineLua('setCEFTyping(' + !!on + ')') }
      // the routes menu's tabs: the players' own routes, and the shipped ones by kind (presets.json)
      scope.tabs = [['user', 'Custom'], ['road', 'Road races'], ['scenic', 'Scenic'], ['gen', 'Generate']]
      scope.tab = 'user'
      scope.inTab = function (r) { return (r.kind || 'user') === scope.tab }
      scope.setTab = function (t) {                      // (not tab = t in the template: ng-if's own scope would keep it)
        scope.tab = t
        if (t === 'gen') return showDraft()
        var first = scope.s.routes.filter(scope.inTab)[0]
        if (first) scope.show(first.name)
      }
      scope.open = function (view) {
        scope.sure = null
        if (view !== 'save') scope.typing(false)
        if (view !== 'routes') { scope.view = view; return }
        var r = named(scope.s.selected) || scope.s.routes[0]
        if (r) scope.tab = r.kind || 'user'                // (the picked route's tab)
        scope.over = true
        if (r) scope.show(r.name)
      }
      scope.close = function () {
        if (!scope.over) return
        scope.over = false
        scope.sure = null
        scope.shared = {}
        scope.typing(false)
        clearTimeout(tileTimer)
      }
      scope.show = function (name) {
        scope.shown = name
        scope.sure = null
        scope.info = {}
        scope.map = { tiles: [] }
        lua('info', name)
      }
      function onKey (e) { if (e.which === 27 && scope.over) scope.$evalAsync(scope.close) }
      document.addEventListener('keydown', onKey, true)
      scope.km = function (r) { return r.dist ? (r.dist / 1000).toFixed(1) + ' km · ' : '' }
      scope.saveDesc = function () { lua('desc', { name: scope.shown, desc: scope.f.desc || '' }) }

      // the map: the whole line fitted into its box (web mercator, one zoom level), BeamNG.Earth's tiles under it
      var tileTimer
      function draw () {
        var box = wrap.querySelector('.br-map'), w = box.clientWidth, h = box.clientHeight
        var pts = scope.info.line
        if (!w || !h || !pts || !pts.length) return
        function xy (p) {
          var s = Math.sin(p[0] * Math.PI / 180)
          return [(p[1] + 180) / 360, 0.5 - Math.log((1 + s) / (1 - s)) / (4 * Math.PI)]
        }
        var m = pts.map(xy)
        var xs = m.map(function (q) { return q[0] }), ys = m.map(function (q) { return q[1] })
        var x0 = Math.min.apply(null, xs), x1 = Math.max.apply(null, xs), y0 = Math.min.apply(null, ys), y1 = Math.max.apply(null, ys)
        var z = Math.floor(Math.log(Math.min((w - 60) / ((x1 - x0) || 1e-9), (h - 60) / ((y1 - y0) || 1e-9)) / 256) / Math.LN2)
        z = Math.max(1, Math.min(16, z))
        var size = 256 * Math.pow(2, z), left = (x0 + x1) / 2 * size - w / 2, top = (y0 + y1) / 2 * size - h / 2
        function px (q) { return [(q[0] * size - left).toFixed(1), (q[1] * size - top).toFixed(1)] }
        var tiles = [], n = Math.pow(2, z)
        for (var x = Math.floor(left / 256); x * 256 < left + w; x++) {
          for (var y = Math.max(0, Math.floor(top / 256)); y * 256 < top + h && y < n; y++) {
            tiles.push({ q: [z, ((x % n) + n) % n, y], key: z + '/' + x + '/' + y,
              style: { left: Math.round(x * 256 - left) + 'px', top: Math.round(y * 256 - top) + 'px', width: '257px', height: '257px' } })
          }
        }
        var stops = scope.info.stops || []
        var marks = stops.map(function (p, i) {
          var at = px(xy(p)), end = i === 0 || i === stops.length - 1
          return { x: at[0], y: at[1], r: end ? 8 : 4, fill: i === 0 ? '#2c5' : end ? '#e33' : '#fd2' }
        })
        // (the finish under the start: a loop shows its start)
        if (marks.length > 1) marks.push(marks.shift())
        scope.map = { tiles: tiles, marks: marks, line: m.map(function (q) { return px(q).join(',') }).join(' ') }
        askTiles()
      }
      function askTiles () {
        clearTimeout(tileTimer)
        var map = scope.map, missing = (map.tiles || []).filter(function (t) { return !t.src })
        if (!scope.over || !missing.length) return
        var list = bngApi.serializeToLua(missing.map(function (t) { return t.q }))
        bngApi.engineLua('beamrace and beamrace.tiles(' + list + ') or {}', function (ready) {
          scope.$evalAsync(function () {
            if (map !== scope.map) return
            missing.forEach(function (t) { t.src = ready && ready[t.q.join('/')] })
            clearTimeout(tileTimer)
            tileTimer = setTimeout(askTiles, 500)
          })
        })
      }
      // the Generate tab: the generated route shown as a saved one is (beamrace.lua: generate, BeamRaceDraft)
      scope.g = { km: 10, loop: false, main: false }
      scope.draft = {}
      scope.generate = function () {
        scope.sure = null
        lua('generate', { km: Math.max(1, Math.min(300, +scope.g.km || 10)), loop: !!scope.g.loop, main: !!scope.g.main })
      }
      function showDraft () {
        scope.shown = null
        scope.sure = null
        scope.info = { line: scope.draft.line, stops: scope.draft.stops }
        scope.map = { tiles: [] }
        setTimeout(function () { scope.$evalAsync(draw) })
      }
      var saving = null          // (the name just saved: shown in Custom once the server lists it)
      scope.saveGen = function () {
        if (!scope.f.name) return
        if (!scope.sure && named(scope.f.name)) { scope.sure = scope.f.name; return }
        saving = scope.f.name
        lua('save', scope.f.name)
        scope.f.name = ''
        scope.sure = null
        scope.typing(false)
      }
      scope.$on('BeamRaceDraft', function (event, d) {
        scope.$evalAsync(function () {
          d = d || {}
          if (!Array.isArray(d.line) || d.line.length < 2) d.line = null     // (an empty Lua table comes as {})
          if (!Array.isArray(d.stops)) d.stops = []
          scope.draft = d
          if (scope.over && scope.tab === 'gen') showDraft()
        })
      })
      scope.$on('BeamRaceShare', function (event, d) {
        scope.$evalAsync(function () { scope.shared = d || {} })
      })
      scope.$on('BeamRaceInfo', function (event, d) {
        scope.$evalAsync(function () {
          if (!d || d.name !== scope.shown) return
          var edited = scope.info.mine && scope.f.desc !== scope.info.desc && scope.f.desc !== d.desc
          scope.info = d
          if (!edited) scope.f.desc = d.desc
          setTimeout(function () { scope.$evalAsync(draw) })    // (the box laid out first)
        })
      })
      scope.fmt = function (s) {
        if (typeof s !== 'number') return '–'
        var m = Math.floor(s / 60), r = (s % 60).toFixed(3)
        return m + ':' + (r < 10 ? '0' : '') + r
      }
      function named (name) { return scope.s.routes.filter(function (r) { return r.name === name })[0] }
      scope.title = function (name) { return (named(name) || {}).title || name }
      scope.picked = function () {      // (a copy: writing best into the route itself showed '– undefined' in Routes)
        var r = named(scope.s.selected) || {}
        return { old: r.old, best: r.best || {} }
      }
      scope.held = function () { return scope.s.state === 'loading' || scope.s.state === 'countdown' }
      scope.status = function () {
        var s = scope.s
        if (s.state === 'loading') return 'Waiting for everyone to load'
        if (s.state === 'countdown') return 'Get ready'
        if (s.state === 'running') return 'CP ' + scope.c.cp + ' / ' + scope.c.n
        if (s.state === 'done') return 'Finished'
        if (s.race) return 'Race on ' + scope.title(s.race.name) + ': you are in at the next start'
        if (s.replay) return 'Replay of ' + scope.title(s.replay)
        return s.selected ? 'Ready' : 'No route picked'
      }
      scope.pick = function (name) { lua('select', name); scope.close() }
      scope.d = function () {           // (gone meanwhile, deleted: an empty page)
        if (scope.tab === 'gen') return scope.draft.line ? { title: 'Generated route', dist: scope.draft.dist, cps: scope.draft.cps, top: [] } : { title: 'Generate a route', top: [] }
        return named(scope.shown) || { top: [] }
      }
      scope.day = function (s) { return s ? new Date(s * 1000).toISOString().slice(0, 10) : '' }
      scope.del = function (name) {
        if (scope.sure !== name) { scope.sure = name; return }
        scope.sure = null
        lua('delete', name)
      }
      scope.clean = function () {
        scope.sure = null
        scope.f.name = (scope.f.name || '').toLowerCase().replace(/[^a-z0-9_-]/g, '')
      }
      scope.save = function () {
        if (!scope.f.name) return
        if (!scope.sure && named(scope.f.name)) { scope.sure = scope.f.name; return }
        lua('save', scope.f.name)
        scope.f.name = ''
        scope.open('main')
      }
      scope.key = function (e) {
        if (e.which === 13) scope.save()
        if (e.which === 27) scope.open('main')
      }

      scope.$on('BeamRaceState', function (event, data) {
        scope.$evalAsync(function () {
          data = data || {}
          // (an empty Lua table comes as {}: lists made lists)
          data.routes = Array.isArray(data.routes) ? data.routes : []
          data.routes.forEach(function (r) { if (!Array.isArray(r.top)) r.top = [] })
          if (data.race && !Array.isArray(data.race.standings)) data.race.standings = []
          scope.s = data
          // (a race or replay under way: the road, not the overview)
          if (data.replay || data.state === 'loading' || data.state === 'countdown' || data.state === 'running') scope.close()
          if (saving && named(saving)) { scope.tab = 'user'; scope.show(saving); saving = null }
          if (scope.over && scope.tab !== 'gen' && !named(scope.shown)) {     // (deleted meanwhile, or the routes only now here)
            var first = data.routes.filter(scope.inTab)[0]
            if (first) scope.show(first.name)
          }
        })
      })
      scope.$on('BeamRaceClock', function (event, data) {
        scope.$evalAsync(function () { scope.c = data || scope.c })
      })
      StreamsManager.add(['electrics'])
      scope.$on('streamsUpdate', function (event, streams) {
        if (!streams.electrics) return
        var fast = streams.electrics.airspeed > (scope.fast ? BACK : FADE)
        if (fast !== scope.fast) scope.$evalAsync(function () { scope.fast = fast; if (fast) scope.close() })
      })
      lua('refresh')
      var again = setInterval(function () { lua('refresh') }, 5000)   // (after a Lua reload; the server's state too)
      scope.$on('$destroy', function () {
        clearInterval(again); clearTimeout(tileTimer); document.removeEventListener('keydown', onKey, true)
        angular.element(wrap).remove(); scope.typing(false); StreamsManager.remove(['electrics'])
      })
    }
  }
}]);
