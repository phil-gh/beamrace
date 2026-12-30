// BeamRace UI app: the saved routes (best time, start, delete), saving the GPS route, the race on now (standings, our
// clock, end it) and the ghost mode. Lua side: lua/ge/extensions/beamrace.lua (M.ui; hooks BeamRaceState / BeamRaceClock).
angular.module('beamng.apps')
.directive('beamRace', [function () {
  var BTN = 'background:rgba(255,255,255,0.12);color:#eee;border:0;border-radius:3px;padding:2px 8px;margin-left:4px;cursor:pointer;'
  var RED = 'background:rgba(200,60,60,0.7);color:#fff;border:0;border-radius:3px;padding:2px 8px;margin-left:4px;cursor:pointer;'
  return {
    template:
      '<div class="bngApp" style="width:100%;height:100%;overflow-y:auto;padding:6px 8px;box-sizing:border-box;font-size:13px;color:#eee;background:rgba(10,12,16,0.75);">' +
        '<div style="display:flex;align-items:center;margin-bottom:6px;">' +
          '<b style="flex:1;font-size:15px;">BeamRace</b>' +
          '<button style="' + BTN + '" ng-click="ui(\'ghost\')" title="ghost: the record run\'s real car, a box, or none">ghost: {{ s.mode }}</button>' +
        '</div>' +

        '<div ng-if="s.race" style="background:rgba(60,140,255,0.15);border-radius:4px;padding:5px 6px;margin-bottom:8px;">' +
          '<div style="display:flex;align-items:center;">' +
            '<span style="flex:1;"><b>{{ s.race.name }}</b> <span style="opacity:.6;">by {{ s.race.by }}</span></span>' +
            '<button style="' + RED + '" ng-click="ui(\'stop\')">End race</button>' +
          '</div>' +
          '<div style="font-size:20px;font-family:monospace;margin:4px 0;">{{ fmt(c.t) }} ' +
            '<span style="font-size:12px;opacity:.75;">{{ status() }}</span></div>' +
          '<div ng-repeat="e in s.race.standings" style="display:flex;font-family:monospace;" ng-style="e.name == s.me && {color:\'#8cf\'}">' +
            '<span style="width:22px;">{{ $index + 1 }}.</span><span style="flex:1;">{{ e.name }}</span>' +
            '<span ng-if="e.best != null">{{ fmt(e.best) }}</span>' +
            '<span ng-if="e.best == null && e.run">CP {{ e.cp }}/{{ s.race.cps + 1 }} {{ fmt(e.t) }}</span>' +
            '<span ng-if="e.best == null && !e.run" style="opacity:.5;">-</span>' +
          '</div>' +
          '<div ng-if="!s.race.standings.length" style="opacity:.6;">nobody has left the start yet</div>' +
        '</div>' +

        '<div ng-repeat="r in s.routes" style="display:flex;align-items:center;padding:2px 0;border-bottom:1px solid rgba(255,255,255,0.07);">' +
          '<span style="flex:1;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;" title="{{ r.cps }} checkpoints, by {{ r.by }}">' +
            '<b>{{ r.name }}</b> <span style="opacity:.6;">{{ r.dist ? (r.dist / 1000).toFixed(1) + \' km\' : \'\' }}</span><br>' +
            '<span ng-if="!r.old" style="font-family:monospace;opacity:.85;">{{ r.best ? fmt(r.best.t) + \' \' + r.best.by : \'no time yet\' }}</span>' +
            '<span ng-if="r.old" style="opacity:.6;">old: save it again (spawn point + start line)</span>' +
          '</span>' +
          '<button style="' + BTN + '" ng-click="ui(\'teleport\', r.name)" ng-disabled="r.old" title="to the spawn point, facing the start line">Teleport</button>' +
          '<button style="' + BTN + '" ng-click="ui(\'start\', r.name)" ng-disabled="r.old" title="everyone lines up; a race on starts anew">Start</button>' +
          '<button style="' + RED + '" ng-click="del(r.name)">{{ sure == r.name ? \'Sure?\' : \'Delete\' }}</button>' +
        '</div>' +
        '<div ng-if="!s.routes.length" style="opacity:.6;">no routes yet</div>' +

        '<div style="margin-top:8px;opacity:.75;font-size:12px;">Plan the route on the BeamNG.Earth map: stop 1 = spawn point, stop 2 = start line, more stops = checkpoints, destination = finish. Save it before driving there:</div>' +
        '<div style="display:flex;margin-top:3px;">' +
          '<input style="flex:1;min-width:0;background:rgba(255,255,255,0.1);color:#fff;border:0;border-radius:3px;padding:2px 6px;" ' +
            'placeholder="name (letters, digits, - _)" maxlength="24" ng-model="f.name" ng-change="clean()">' +
          '<button style="' + BTN + '" ng-click="saveRoute()" ng-disabled="!f.name">Save GPS route</button>' +
        '</div>' +
      '</div>',
    replace: true,
    link: function (scope) {
      'use strict'
      scope.s = { routes: [], race: null, mode: 'car', me: '', state: 'idle' }
      scope.c = { t: 0, cp: 0, n: 0, state: 'idle' }
      scope.f = { name: '' }
      scope.sure = null

      function lua (cmd, arg) {
        bngApi.engineLua('if beamrace then beamrace.ui(' + bngApi.serializeToLua(cmd) + ', ' +
          bngApi.serializeToLua(arg || '') + ') end')
      }
      scope.ui = lua
      scope.fmt = function (s) {
        s = s || 0
        var m = Math.floor(s / 60), r = (s % 60).toFixed(3)
        return m + ':' + (r < 10 ? '0' : '') + r
      }
      scope.status = function () {
        var st = scope.c.state || scope.s.state
        if (st === 'running') return 'CP ' + scope.c.cp + '/' + scope.c.n
        if (st === 'loading') return 'lining up: waiting for everyone'
        if (st === 'countdown') return 'get ready'
        if (st === 'done') return 'finished, or wait for the next Start'
        return ''
      }
      scope.clean = function () { scope.f.name = (scope.f.name || '').toLowerCase().replace(/[^a-z0-9_-]/g, '') }
      scope.saveRoute = function () {
        if (!scope.f.name) return
        lua('save', scope.f.name)
        scope.f.name = ''
      }
      scope.del = function (name) {
        if (scope.sure !== name) { scope.sure = name; return }
        scope.sure = null
        lua('delete', name)
      }

      scope.$on('BeamRaceState', function (event, data) {
        scope.$evalAsync(function () {
          data = data || {}
          // (an empty Lua table comes as {}: lists made lists)
          data.routes = Array.isArray(data.routes) ? data.routes : []
          if (data.race && !Array.isArray(data.race.standings)) data.race.standings = []
          scope.s = data
          if (data.state !== 'running') scope.c = { t: 0, cp: 0, n: 0, state: data.state }
        })
      })
      scope.$on('BeamRaceClock', function (event, data) {
        scope.$evalAsync(function () { scope.c = data || scope.c })
      })
      lua('refresh')
      var again = setInterval(function () { lua('refresh') }, 5000)   // (after a Lua reload; the server's state too)
      scope.$on('$destroy', function () { clearInterval(again) })
    }
  }
}]);
