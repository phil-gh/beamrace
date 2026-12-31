// BeamRace UI app: clock and Start for the selected route, the race's standings; own pages for the route list, a route's
// details (its scoreboard, each run replayed) and for saving the GPS route. Lua side: lua/ge/extensions/beamrace.lua (M.ui; hooks BeamRaceState / BeamRaceClock).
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
    '.br-app small{opacity:.6;font-weight:400;white-space:nowrap}' +
    '.br-app .br-top{display:flex;align-items:center;gap:8px;font-size:14px;font-variant-numeric:tabular-nums;margin-bottom:4px}' +
    '.br-app .br-top button{flex:none;min-width:44px;min-height:36px}' +
    '.br-app input[type=text]{all:unset;box-sizing:border-box;width:100%;min-height:44px;padding:8px 10px;border-radius:8px;background:rgba(255,255,255,.12);font-size:16px;cursor:text}' +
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
            '<button class="br-go" ng-if="s.selected && !picked().old" ng-click="ui(\'start\', s.selected)" title="everyone lines up; a race on starts anew">START {{ s.selected }}</button>' +
            '<button class="br-go" ng-if="!s.selected || picked().old" ng-click="open(\'routes\')">Pick a route</button>' +
          '</div>' +
        '</div>' +

        '<div class="br-page" ng-if="view === \'routes\'">' +
          '<div class="br-tabs"><a ng-repeat="t in tabs" ng-class="{\'br-on\': tab === t[0]}" ng-click="setTab(t[0])">{{ t[1] }}</a></div>' +
          '<div class="br-list">' +
            '<div class="br-status" ng-if="!(s.routes | filter:inTab).length">no routes here yet</div>' +
            '<div class="br-row" ng-repeat="r in s.routes | filter:inTab">' +
              '<button class="br-name" ng-class="{\'br-picked\': r.name === s.selected}" ng-click="pick(r.name)" ng-disabled="r.old" title="{{ r.cps }} checkpoints, by {{ r.by }}">' +
                '<span style="overflow:hidden;text-overflow:ellipsis;white-space:nowrap">{{ r.name }}</span>' +
                '<small ng-if="!r.old">{{ r.dist ? (r.dist / 1000).toFixed(1) + \' km · \' : \'\' }}{{ r.best ? fmt(r.best.t) + \' \' + r.best.by : \'no time yet\' }}</small>' +
                '<small ng-if="r.old">old: save it again</small>' +
              '</button>' +
              '<button class="br-del" ng-click="details(r.name)" ng-disabled="r.old" title="its scoreboard: the best runs, each to replay">›</button>' +
              '<button class="br-del" ng-if="!r.kind" ng-class="{\'br-red\': sure === r.name}" ng-click="del(r.name)">{{ sure === r.name ? \'Delete?\' : \'✕\' }}</button>' +
            '</div>' +
          '</div>' +
          '<div class="br-buttons"><button ng-click="open(\'main\')">Back</button></div>' +
        '</div>' +

        '<div class="br-page" ng-if="view === \'details\'">' +
          '<div class="br-head"><b style="overflow:hidden;text-overflow:ellipsis;white-space:nowrap">{{ d().name }}</b>' +
            '<small>{{ d().dist ? (d().dist / 1000).toFixed(1) + \' km · \' : \'\' }}{{ d().cps }} CP · by {{ d().by }}</small></div>' +
          '<div class="br-list">' +
            '<div class="br-status" ng-if="!d().top.length">no times yet</div>' +
            '<div class="br-top" ng-repeat="e in d().top">' +
              '<span style="opacity:.6">{{ $index + 1 }}.</span><b>{{ fmt(e.t) }}</b>' +
              '<span style="flex:1;overflow:hidden;text-overflow:ellipsis;white-space:nowrap">{{ e.by }}</span>' +
              '<small>{{ day(e.date) }}</small>' +
              '<button ng-click="ui(\'replay\', d().name + \' \' + ($index + 1))" ng-disabled="s.race || s.replay || held()" title="replay this run: script AI drives it in its car (everyone watching, with the option below)">▶</button>' +
            '</div>' +
          '</div>' +
          '<label class="br-opt"><input type="checkbox" ng-checked="s.everyone" ng-click="ui(\'everyone\')"> Replays for everyone</label>' +
          '<div class="br-buttons"><button ng-click="open(\'routes\')">Back</button>' +
            '<button class="br-go" ng-click="pick(d().name)">Pick {{ d().name }}</button></div>' +
        '</div>' +

        '<div class="br-page" ng-if="view === \'save\'">' +
          '<div class="br-status">Save GPS route</div>' +
          '<input type="text" maxlength="24" placeholder="name (letters, digits, - _)" ng-model="f.name" ng-change="clean()" ng-focus="typing(true)" ng-blur="typing(false)" ng-keydown="key($event)">' +
          '<div class="br-list" style="font-size:12px;opacity:.7">Plan it on the BeamNG.Earth map first: stop 1 = spawn point, stop 2 = start line, more stops = checkpoints, destination = finish. Save before driving there.</div>' +
          '<div class="br-status" ng-if="sure">A route of that name exists: its times are lost</div>' +
          '<div class="br-buttons"><button ng-click="open(\'main\')">Cancel</button>' +
            '<button class="br-go" ng-click="save()" ng-disabled="!f.name">{{ sure ? \'Overwrite\' : \'Save\' }}</button></div>' +
        '</div>' +
      '</div>',
    link: function (scope) {
      'use strict'
      scope.s = { routes: [], race: null, mode: 'car', me: '', state: 'idle' }
      scope.c = { t: 0, cp: 0, n: 0 }
      scope.f = { name: '' }
      scope.view = 'main'
      scope.sure = null

      function lua (cmd, arg) {
        bngApi.engineLua('if beamrace then beamrace.ui(' + bngApi.serializeToLua(cmd) + ', ' +
          bngApi.serializeToLua(arg || '') + ') end')
      }
      scope.ui = lua
      // (while typing, the keys must not drive the car)
      scope.typing = function (on) { bngApi.engineLua('setCEFTyping(' + !!on + ')') }
      // the routes menu's tabs: the players' own routes, and the shipped ones by kind (presets.json)
      scope.tabs = [['user', 'Custom'], ['road', 'Road races'], ['scenic', 'Scenic']]
      scope.tab = 'user'
      scope.inTab = function (r) { return (r.kind || 'user') === scope.tab }
      scope.setTab = function (t) { scope.tab = t }     // (not tab = t in the template: ng-if's own scope would keep it)
      scope.open = function (view) {
        var r = view === 'routes' && named(scope.shown || scope.s.selected)
        if (r) scope.tab = r.kind || 'user'                // (the picked route's tab)
        if (view !== 'details') scope.shown = null
        scope.view = view
        scope.sure = null
        if (view !== 'save') scope.typing(false)
      }
      scope.fmt = function (s) {
        if (typeof s !== 'number') return '–'
        var m = Math.floor(s / 60), r = (s % 60).toFixed(3)
        return m + ':' + (r < 10 ? '0' : '') + r
      }
      function named (name) { return scope.s.routes.filter(function (r) { return r.name === name })[0] }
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
        if (s.race) return 'Race on ' + s.race.name + ': you are in at the next start'
        if (s.replay) return 'Replay of ' + s.replay
        return s.selected ? 'Ready' : 'No route picked'
      }
      scope.pick = function (name) { lua('select', name); scope.open('main') }
      scope.details = function (name) { scope.open('details'); scope.shown = name }
      scope.d = function () { return named(scope.shown) || { top: [] } }   // (gone meanwhile, deleted: an empty page)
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
        })
      })
      scope.$on('BeamRaceClock', function (event, data) {
        scope.$evalAsync(function () { scope.c = data || scope.c })
      })
      StreamsManager.add(['electrics'])
      scope.$on('streamsUpdate', function (event, streams) {
        if (!streams.electrics) return
        var fast = streams.electrics.airspeed > (scope.fast ? BACK : FADE)
        if (fast !== scope.fast) scope.$evalAsync(function () { scope.fast = fast })
      })
      lua('refresh')
      var again = setInterval(function () { lua('refresh') }, 5000)   // (after a Lua reload; the server's state too)
      scope.$on('$destroy', function () { clearInterval(again); scope.typing(false); StreamsManager.remove(['electrics']) })
    }
  }
}]);
