import Foundation

extension LXScriptRuntime {
    /// 注入到 JSContext 里的宿主外壳。所有与 Swift 的交互都走 `__lx*` 这组原生函数，
    /// 脚本本身只会看到 `globalThis.lx` 这一套官方 API。
    static let bootstrapScript: String = #"""
    (function () {
      var g = typeof globalThis !== 'undefined' ? globalThis : this
      var sequence = 0
      var handlers = {}
      var timers = {}
      var pendingHTTP = {}

      function nextId() { sequence += 1; return sequence }

      function toBytes(value) {
        if (!value) return []
        if (value instanceof Uint8Array) return Array.prototype.slice.call(value)
        if (Array.isArray(value)) return value
        if (typeof value === 'string') return __lxBytesFromUTF8(value)
        if (typeof value === 'object' && value.__lxBytes) return value.__lxBytes
        return []
      }
      g.__lxToBytes = toBytes

      function normalize(value) {
        if (value === undefined || value === null) return null
        if (value instanceof Uint8Array) return { '__lxBytes': Array.prototype.slice.call(value) }
        if (Array.isArray(value)) {
          var list = []
          for (var i = 0; i < value.length; i += 1) list.push(normalize(value[i]))
          return list
        }
        if (typeof value === 'object') {
          var object = {}
          for (var key in value) {
            if (Object.prototype.hasOwnProperty.call(value, key)) object[key] = normalize(value[key])
          }
          return object
        }
        if (typeof value === 'function') return null
        return value
      }

      function errorText(reason) {
        if (!reason) return String(reason)
        if (reason.message) return String(reason.message)
        if (reason.msg) return String(reason.msg)
        return String(reason)
      }

      g.__lxAwaitWithId = function (id, promise) {
        try {
          Promise.resolve(promise).then(function (value) {
            var text
            try {
              var normalized = normalize(value)
              text = normalized === undefined ? 'null' : JSON.stringify(normalized)
            } catch (error) {
              __lxRejectResult(id, '返回值无法序列化: ' + errorText(error))
              return
            }
            __lxResolveResult(id, text)
          }, function (reason) {
            __lxRejectResult(id, errorText(reason))
          })
        } catch (error) {
          __lxRejectResult(id, errorText(error))
        }
      }

      g.__lxDispatch = function (eventName, payloadJSON) {
        var handler = handlers[eventName]
        if (typeof handler !== 'function') return null
        try {
          return handler(payloadJSON ? JSON.parse(payloadJSON) : undefined)
        } catch (error) {
          return Promise.reject(error)
        }
      }

      g.__lxTimerFire = function (id) {
        var callback = timers[id]
        delete timers[id]
        if (typeof callback === 'function') {
          try { callback() } catch (error) { __lxLog('error', errorText(error)) }
        }
      }

      g.setTimeout = function (callback, delay) {
        var id = nextId()
        timers[id] = callback
        __lxScheduleTimer(id, Number(delay) || 0)
        return id
      }
      g.clearTimeout = function (id) {
        var key = Number(id)
        delete timers[key]
        __lxCancelTimer(key)
      }
      // 洛雪移动版只保证 setTimeout；setInterval 用一次性定时器代替，避免脚本挂住宿主。
      g.setInterval = function (callback, delay) { return g.setTimeout(callback, delay) }
      g.clearInterval = g.clearTimeout

      function joinArguments(args) {
        var list = []
        for (var i = 0; i < args.length; i += 1) {
          var item = args[i]
          if (typeof item === 'object' && item !== null) {
            try { list.push(JSON.stringify(normalize(item))) } catch (error) { list.push(String(item)) }
          } else {
            list.push(String(item))
          }
        }
        return list.join(' ')
      }
      g.console = {
        log: function () { __lxLog('log', joinArguments(arguments)) },
        info: function () { __lxLog('info', joinArguments(arguments)) },
        warn: function () { __lxLog('warn', joinArguments(arguments)) },
        error: function () { __lxLog('error', joinArguments(arguments)) }
      }

      g.__lxHTTPCallback = function (id, errorText, responseJSON) {
        var callback = pendingHTTP[id]
        delete pendingHTTP[id]
        if (typeof callback !== 'function') return
        if (errorText) {
          callback(new Error(String(errorText)), null, null)
          return
        }
        var response = {}
        try { response = JSON.parse(responseJSON) } catch (error) { response = {} }
        callback(null, response, response.body)
      }

      var lx = {}
      lx.version = __lxVersion
      lx.env = 'mobile'
      lx.currentScriptInfo = JSON.parse(__lxScriptInfoJSON)
      lx.EVENT_NAMES = { inited: 'inited', request: 'request', updateAlert: 'updateAlert' }

      lx.on = function (eventName, handler) {
        if (typeof handler === 'function') handlers[eventName] = handler
      }
      lx.send = function (eventName, value) {
        if (eventName === lx.EVENT_NAMES.inited) {
          __lxInited(JSON.stringify(normalize(value)))
          return
        }
        if (eventName === lx.EVENT_NAMES.updateAlert) {
          __lxUpdateAlert(JSON.stringify(normalize(value)))
        }
      }
      lx.request = function (url, options, callback) {
        var id = nextId()
        var payload = { url: String(url), options: normalize(options || {}) }
        pendingHTTP[id] = callback
        __lxHTTPRequest(id, JSON.stringify(payload))
        return function () {
          delete pendingHTTP[id]
          __lxCancelHTTP(id)
        }
      }

      function asText(value) {
        if (value instanceof Uint8Array) return __lxBufToString(toBytes(value), 'utf8')
        return String(value)
      }

      var utils = {
        buffer: {
          from: function (input, format) {
            return new Uint8Array(__lxBufferFrom(String(input), String(format || 'utf8')))
          },
          bufToString: function (buffer, format) {
            return __lxBufToString(toBytes(buffer), String(format || 'utf8'))
          }
        },
        crypto: {
          md5: function (input) { return __lxMD5(asText(input)) },
          aesEncrypt: function (buffer, mode, key, iv) {
            return new Uint8Array(__lxAESEncrypt(
              toBytes(buffer),
              String(mode),
              asText(key),
              iv === undefined || iv === null ? '' : asText(iv)
            ))
          },
          randomBytes: function (size) {
            return new Uint8Array(__lxRandom(Number(size) || 0))
          },
          rsaEncrypt: function (buffer, key) {
            return new Uint8Array(__lxRSAEncrypt(toBytes(buffer), asText(key)))
          }
        },
        zlib: {
          inflate: function () { return Promise.reject(new Error('宿主未实现 zlib.inflate')) },
          deflate: function () { return Promise.reject(new Error('宿主未实现 zlib.deflate')) }
        }
      }
      lx.utils = utils

      g.atob = function (text) { return __lxBufToString(__lxBufferFrom(String(text), 'base64'), 'utf8') }
      g.btoa = function (text) { return __lxBufToString(__lxBytesFromUTF8(String(text)), 'base64') }
      g.lx = lx
    })()
    """#
}
