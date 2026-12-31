// Local, deterministic control-state tests for the exact bundled client.
// These inject network and permission transitions. Audio and RTDB integration
// are exercised separately by tools/test-lounge-voice.mjs.
import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import { test } from 'node:test'
import { createContext, runInContext } from 'node:vm'

const html = await readFile(new URL('../../NEXUS/Features/Discovery/Views/lounge-voice.html', import.meta.url), 'utf8')
const script = html.match(/<script>([\s\S]*?)<\/script>/)[1]

async function client() {
  const fields = new Map()
  const element = id => {
    if (!fields.has(id)) fields.set(id, {
      textContent: '', dataset: {}, lastElementChild: {}, classList: {add() {}, toggle() {}, remove() {}},
      closest() { return this }, querySelector() { return this }, pause() {}, focus() {}
    })
    return fields.get(id)
  }
  const bridge = { async postMessage(message) {
    if (message.op === 'setup') return {offerer:true, label:'Member', room:'Room', nativeControl:true}
    if (message.op === 'read') throw Error('PRIVATE_TRANSPORT_DETAIL')
    if (message.op === 'suspensionEnd') return null
    return true
  } }
  const sandbox = createContext({
    crypto:{randomUUID:()=>'local'}, performance:{now:()=>sandbox.clock}, clock:1,
    document:{body:element('body'),getElementById:element,addEventListener(){}},
    window:{addEventListener(){},webkit:{messageHandlers:{loungeVoice:bridge}}},
    clearInterval
  })
  const run = code => runInContext(code,sandbox)
  run(script)
  await new Promise(resolve=>setImmediate(resolve))
  assert.equal(element('status').textContent,'Ready to join voice')
  run(`
    remoteSession = "peer";
    const reply = {session:"peer", target:session, state:"answer"};
    pc = {getReceivers:()=>[], close(){}, connectionState:"connected"};
    const track = {enabled:true, readyState:"live", stop(){this.readyState="ended"}};
    microphone = track;
    sender = {track};
    function step(state) {
        pc.connectionState=state;
        connectionChanged({currentTarget:pc});
    }
    step("connected");
  `)
  assert.equal(element('selfState').textContent,'Mic on')
  return {run,element}
}

test('a transient route loss invalidates pending input and requires a fresh paired read before listening', async () => {
  const {run,element} = await client()
  run('const priorIntent = intent; step("disconnected")')
  assert.ok(run('intent > priorIntent && !track.enabled'))
  assert.ok(element('speaker').muted && element('mic').disabled)
  run('step("connected"); checkRecovery(undefined,reply)')
  await element('mic').onclick()
  assert.ok(element('speaker').muted && !run('track.enabled'))
  run('const old = recovery.check; step("disconnected"); step("connected"); checkRecovery(old,reply)')
  assert.ok(element('speaker').muted)
  run('checkRecovery(recovery.check,reply)')
  assert.equal(element('speaker').muted,false)
  assert.equal(element('selfState').textContent,'Muted')
  assert.equal(run('track.enabled'),false)
  await element('mic').onclick()
  assert.equal(run('track.enabled'),true)
})

test('a deafened client stays deafened and silent across recovery', async () => {
  const {run,element} = await client()
  element('deafen').onclick()
  run('step("disconnected"); step("connected"); checkRecovery(recovery.check,reply)')
  assert.equal(element('selfState').textContent,'Deafened')
  assert.ok(element('speaker').muted && !run('track.enabled'))
})

for (const [name,operation] of [
  ['repeated drops cannot extend the original grace period',
    'step("disconnected"); clock=5200; step("disconnected"); step("connected"); clock=5502; checkRecovery(recovery.check,reply)'],
  ['another peer session cannot resume audio',
    'step("disconnected"); step("connected"); checkRecovery(recovery.check,{...reply,session:"someoneElse"})'],
  ['a different target cannot resume audio',
    'step("disconnected"); step("connected"); checkRecovery(recovery.check,{...reply,target:"someoneElse"})'],
  ['an ended signal cannot resume audio',
    'step("disconnected"); step("connected"); checkRecovery(recovery.check,{...reply,state:"ended"})'],
  ['permanent route failure closes the media immediately', 'step("failed")']
]) test(name, async () => {
  const {run,element} = await client()
  run(operation)
  assert.ok(run('!running && !pc && !microphone && !track.enabled && track.readyState==="ended"'))
  assert.equal(element('speaker').muted,true)
})

test('raw transport errors never become room status text', async () => {
  const {run,element} = await client()
  await run('joinVoice(true)')
  assert.match(element('status').textContent,/Voice stopped/)
  assert.doesNotMatch(element('status').textContent,/PRIVATE_TRANSPORT_DETAIL/)
  assert.ok(run('!running && !pc && !microphone'))
})

test('deafen toggles the icon and audio independently of microphone capture', async () => {
  const {run,element}=await client()
  const toggle=element('deafen')
  assert.match(html, /<button id="deafen"[^>]*>[\s\S]*?<svg[^>]+stroke="currentColor"/)
  assert.match(html,/#deafen\[data-deafened=true\] \.circle svg\{display:block\}/)
  for(let pass=0;pass<2;pass++){
    toggle.onclick()
    assert.equal(toggle.dataset.deafened,'true')
    assert.equal(toggle.lastElementChild.textContent,'Undeafen')
    assert.ok(element('speaker').muted && !run('track.enabled'))
    toggle.onclick()
    assert.equal(toggle.dataset.deafened,'false')
    assert.equal(toggle.lastElementChild.textContent,'Deafen')
    assert.equal(element('speaker').muted,false)
    assert.equal(run('track.enabled'),false)
  }
})
