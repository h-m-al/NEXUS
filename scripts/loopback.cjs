// Validation only. Block external destinations before DNS lookup.
const net = require('node:net')
const connect = net.Socket.prototype.connect
net.Socket.prototype.connect = function(...args) {
 const p = Array.isArray(args[0]) ? args[0] : args
 const opt = p[0]
 const host = typeof opt === 'object' ? opt.host ?? opt.hostname : typeof p[1]==='string' ? p[1] : undefined
 if(host && !['127.0.0.1','::1','localhost','[::1]'].includes(host)) {
   const e = Object.assign(new Error('Local validation only'), {code:'ENETUNREACH'})
   process.nextTick(() => this.destroy(e))
   return this
 }
 return connect.apply(this,args)
}
