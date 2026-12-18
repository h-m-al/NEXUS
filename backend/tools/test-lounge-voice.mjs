// Runs the shipped media client in two independent Chromium profiles against loopback Firebase.
import assert from 'node:assert/strict'
import { execFile, spawn } from 'node:child_process'
import { randomUUID } from 'node:crypto'
import { mkdtemp, readFile, writeFile, rm } from 'node:fs/promises'
import { createServer } from 'node:http'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { promisify } from 'node:util'
import { setTimeout as delay } from 'node:timers/promises'
import { checkEnvironment, loungeSuspension, presence as publicPresence, squadPresence, user, voiceSignal } from '../tests/client.mjs'

checkEnvironment()
const browser = process.env.NEXUS_TEST_BROWSER
assert.ok(browser, 'Set NEXUS_TEST_BROWSER to an installed Chromium or Brave executable.')
const source = await readFile(new URL('../../NEXUS/Features/Discovery/Views/lounge-voice.html', import.meta.url), 'utf8')
const squad = process.argv.includes('--squad')
const room = (squad ? 'voice-squad-' : 'sound-') + randomUUID()
const presence = squad ? squadPresence : publicPresence
const folder = await mkdtemp(join(tmpdir(), 'nexus-audio-test-'))
const [one, two] = await Promise.all([user(), user()])
const children = []
const servers = []
const reports = new Map()
const actions = new Map()
const failures = []
const run = promisify(execFile)
const executable = join(folder, process.platform === 'win32' ? 'review.exe' : 'review')
const project = fileURLToPath(new URL('../../', import.meta.url))
const check = async response => { assert.equal(response.status, 200); return response.body }

// Only test code analyses the decoded remote track. The app never records or inspects speech.
const instrumentation = `
window.webkit = {messageHandlers:{loungeVoice:{postMessage: async message => {
    const res = await fetch("signal", {method:"POST",body:JSON.stringify(message)});
    if (!res.ok) throw Error("Room access ended.");
    return res.json();
}}}};
addEventListener("load", async () => {
    let analyser, context, lastStream;
    // Trigger the permission-denied branch once. All successful captures still use the browser's audio device.
    const capture = navigator.mediaDevices.getUserMedia.bind(navigator.mediaDevices);
    navigator.mediaDevices.getUserMedia = async constraints => {
        if (sessionStorage.getItem("denyNext")) {
            sessionStorage.removeItem("denyNext");
            throw new DOMException("Denied by fixture","NotAllowedError");
        }
        return capture(constraints);
    };
    while (true) {
        const audio = document.getElementById("speaker");
        const stream = audio.srcObject;
        let hz = 0, peak = -120;
        if (stream) {
            if (stream !== lastStream) {
                context = new AudioContext(); await context.resume();
                analyser = context.createAnalyser(); analyser.fftSize = 2048; analyser.smoothingTimeConstant = 0;
                context.createMediaStreamSource(stream).connect(analyser);
                lastStream = stream;
            }
            const bins = new Float32Array(analyser.frequencyBinCount);
            analyser.getFloatFrequencyData(bins);
            for (let i = 2; i < bins.length; i++) if (bins[i] > peak) { peak = bins[i]; hz = i * context.sampleRate / analyser.fftSize; }
        }
        const data = {transmitting:document.getElementById("mic").getAttribute("aria-pressed") === "true",
                      highlighted:document.getElementById("selfState").closest(".card").classList.contains("transmitting"),
                      status:document.getElementById("status").textContent, input:document.getElementById("selfState").textContent,
                      hint:document.getElementById("hint").textContent, remote:document.getElementById("peerState").textContent, returnTime:document.querySelector("#status time")?.dateTime, confirming:document.getElementById("leaveDialog").open, deaf:audio.muted, icons:[...document.images].every(img => img.complete && img.naturalWidth > 0), hz, peak, receiving:Boolean(stream)};
        const res = await fetch("result", {method:"POST",body:JSON.stringify(data)});
        const action = await res.json();
        if (action === 'listenOnly') { sessionStorage.setItem("denyNext","1"); document.getElementById("join").click(); }
        else if (action === 'reopen') { location.reload(); return; }
        else if (action) document.getElementById(action).click();
        await new Promise(r => setTimeout(r, 100));
    }
});
`

function tone(hz) {
    const rate = 48000, samples = rate * 2, bytes = samples * 2
    const wav = Buffer.alloc(44 + bytes)
    wav.write('RIFF'); wav.writeUInt32LE(36 + bytes, 4); wav.write('WAVEfmt ', 8)
    wav.writeUInt32LE(16, 16); wav.writeUInt16LE(1, 20); wav.writeUInt16LE(1, 22)
    wav.writeUInt32LE(rate, 24); wav.writeUInt32LE(rate * 2, 28); wav.writeUInt16LE(2, 32)
    wav.writeUInt16LE(16, 34); wav.write('data', 36); wav.writeUInt32LE(bytes, 40)
    for (let n = 0; n < samples; n++) wav.writeInt16LE(Math.round(16000 * Math.sin(2 * Math.PI * hz * n / rate)), 44 + 2 * n)
    return wav
}

async function start(actor, peer, hz) {
    const capability = '/' + randomUUID() + '/'
    const server = createServer(async (req, res) => {
        if (!req.url.startsWith(capability)) { res.writeHead(404).end(); return }
        try {
            const path = req.url.slice(capability.length)
            if (!path) {
                const page = source.replace("default-src 'none';", "default-src 'none'; connect-src 'self';")
                    .replace('<script>', '<script>' + instrumentation + '</script><script>')
                res.writeHead(200, {'content-type':'text/html; charset=utf-8'}).end(page); return
            }
            if (/^nexus-voice-(mic|mic-off|headphones|leave|confirm-leave)\.svg$/.test(path)) {
                const icon = await readFile(new URL('../../NEXUS/Features/Discovery/Views/' + path, import.meta.url))
                res.writeHead(200, {'content-type':'image/svg+xml'}).end(icon); return
            }
            let raw = ''
            for await (const part of req) raw += part
            const data = JSON.parse(raw)
            if (path === 'result') {
                if (process.env.NEXUS_VOICE_TRACE && data.status !== reports.get(actor)?.status) console.error(hz, data.status)
                reports.set(actor, data)
                const action = actions.get(actor); actions.delete(actor)
                res.end(JSON.stringify(action ?? null)); return
            }
            assert.equal(path, 'signal')
            if (data.op === 'setup') { res.end(JSON.stringify({room,label:'Member',offerer:actor.uid < peer.uid})); return }
            if (data.op === 'suspensionEnd') {
                const deadline = await loungeSuspension(actor.uid, actor)
                res.end(JSON.stringify(deadline.status === 200 ? deadline.body : null)); return
            }
            let reply
            if (data.op === 'leave') reply = await presence(room, actor.uid, actor, 'DELETE')
            else if (data.op === 'read') reply = await voiceSignal(room, peer, actor, actor)
            else if (data.op === 'write') reply = await voiceSignal(room, actor, peer, actor, data.packet)
            else throw Error('Unexpected test bridge operation')
            res.writeHead(reply.status).end(JSON.stringify(reply.body))
        } catch (err) { failures.push(err.message); res.writeHead(500).end() }
    })
    servers.push(server)
    await new Promise(resolve => server.listen(0, '127.0.0.1', resolve))
    const file = join(folder, hz + '.wav')
    await writeFile(file, tone(hz))
    const child = spawn(browser, ['--headless=new','--no-proxy-server','--enable-logging=stderr','--no-first-run','--no-default-browser-check',
        '--disable-background-networking','--disable-component-update','--disable-sync','--disable-extensions',
        '--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE 127.0.0.1, EXCLUDE localhost','--autoplay-policy=no-user-gesture-required',
        '--use-fake-device-for-media-stream','--use-fake-ui-for-media-stream','--use-file-for-fake-audio-capture=' + file,
        '--user-data-dir=' + join(folder, 'profile-' + hz), 'http://127.0.0.1:' + server.address().port + capability],
        {stdio:['ignore','ignore',process.env.NEXUS_VOICE_TRACE ? 'inherit' : 'ignore'],windowsHide:true})
    child.on('exit', (code,signal) => { if (process.env.NEXUS_VOICE_TRACE) console.error('browser exit', code,signal) });
    child.on('error', e => failures.push(e.message))
    children.push(child)
}

async function until(name, matches) {
    const end = Date.now() + 35000
    while (Date.now() < end) {
        const a = reports.get(one), b = reports.get(two)
        if (a && b && matches(a,b)) { console.log('PASS', name); return }
        if (failures.length) throw Error(failures.join(', '))
        await delay(150)
    }
    throw Error(name + ' timed out: ' + JSON.stringify([...reports.values()]))
}
const hears = (state, hz) => state.peak > -55 && Math.abs(state.hz - hz) < 50
const quiet = state => state.peak < -66
try {
    const core = join(project, 'NEXUS/Features/Discovery/Core')
    await run('swiftc', ['-parse-as-library','-swift-version','5',
        ...['FirebaseIdentityService','FirebaseCaseService','FirebaseLoungeService','FirebaseSquadMembership','FirebaseSquadDirectory'].map(name => join(core, name+'.swift')),
        join(project,'tools/FirebaseVoiceReviewSmoke.swift'),'-o',executable], {timeout:180000})
    const moderator = await user({reviewer:true})
    const login = ({email,password}) => ({email,password})
    const env = {...process.env, NEXUS_VOICE_REVIEW_FIXTURE:JSON.stringify({room,reporter:login(one),target:login(two),reviewer:login(moderator)})}
    if (squad) {
        await run(executable, ['squad'], {env,timeout:30000})
        const outsider = await user()
        assert.ok([401,403].includes((await presence(room, outsider.uid, outsider, 'PUT', true)).status))
        console.log('PASS Swift squad creation, discovery, two real seats and protected lounge Join')
    } else {
        await Promise.all([one,two].map(async actor => check(await presence(room, actor.uid, actor, 'PUT', true))))
    }
    await Promise.all([start(one,two,480),start(two,one,960)])
    await until('voice requires an explicit join from both members', (a,b) => a.status === 'Ready to join voice' && b.status === a.status && a.icons && b.icons)
    actions.set(one,'join'); actions.set(two,'join')
    await until('both peers connect muted', (a,b) => [a,b].every(x => x.status.startsWith('Live') && x.input === 'Muted' && quiet(x)))
    actions.set(one,'mic'); actions.set(two,'mic')
    await until('each decodes the other microphone frequency', (a,b) => hears(a,960) && hears(b,480))
    await until('both transmitting indicators reflect live audio', (a,b) => [a,b].every(x => x.transmitting && x.highlighted && x.input === 'Mic on'))
    actions.set(one,'mic')
    await until('muting one silences only its outgoing audio', (a,b) => a.input === 'Muted' && b.remote === 'Muted' && quiet(b) && hears(a,960))
    await until('mute clears only the local transmitting indicator', (a,b) => !a.transmitting && !a.highlighted && b.transmitting)
    actions.set(one,'mic')
    await until('unmuting restores both directions', (a,b) => hears(a,960) && hears(b,480))
    actions.set(two,'deafen')
    await until('deafen silences playback and outgoing audio', (a,b) => b.deaf && b.input === 'Deafened' && a.remote === 'Deafened' && quiet(a))
    actions.set(two,'leave')
    await until('leaving asks for confirmation', (a,b) => b.confirming && b.receiving)
    actions.set(two,'stay')
    await until('staying keeps the call connected', (a,b) => !b.confirming && b.status.startsWith('Live') && a.receiving)
    actions.set(two,'leave')
    await until('leave can be confirmed after staying', (a,b) => b.confirming)
    actions.set(two,'confirmLeave')
    await until('leaving releases both audio streams', (a,b) => !a.receiving && !b.receiving && b.status === 'You left the lounge.')
    const members = await check(await presence(room, null, one))
    assert.deepEqual(members, {[one.uid]:true})
    console.log('PASS leaving also removed the departing room member')
    await check(await presence(room, two.uid, two, 'PUT', true))
    actions.set(one,'reopen'); actions.set(two,'reopen')
    await until('both members can reopen after leaving', (a,b) => a.status === 'Ready to join voice' && b.status === a.status && a.icons && b.icons)
    actions.set(one,'join'); actions.set(two,'listenOnly')
    await until('denied microphone rejoins listen-only', (a,b) => a.status.startsWith('Live') && a.input === 'Muted' && b.input === 'Listen-only' && a.remote === 'Listen-only')
    actions.set(one,'mic')
    await until('listen-only hears the other speaker and sends silence', (a,b) => hears(b,480) && quiet(a))
    actions.set(two,'mic')
    await until('both directions work after rejoining', (a,b) => hears(a,960) && hears(b,480))
    const decision = await run(executable, ['review'], {env,timeout:45000})
    const deadline = Number(decision.stdout.trim())
    assert.ok(Number.isSafeInteger(deadline) && deadline > Date.now())
    console.log('PASS the player report and moderator decision produced a seven-day receipt through the Swift app services')
    await until('an active suspension cuts both streams', (a,b) => !a.receiving && !b.receiving && !a.status.startsWith('Live') && !b.status.startsWith('Live'))
    await until('only the suspended member sees the return time from the moderator decision',
        (a,b) => !a.returnTime && Date.parse(b.returnTime) === deadline && b.status.includes('suspended'))
    actions.set(two,'leave')
    await until('suspended member can still choose to leave', (a,b) => b.confirming)
    actions.set(two,'confirmLeave')
    await until('suspended member left the room', (a,b) => b.status === 'You left the lounge.')
    const denied = await run(executable, ['rejoin'], {env,timeout:15000})
    assert.equal(Number(denied.stdout.trim()), deadline)
    console.log('PASS a fresh Join returns the same deadline as the live interruption and the receipt')

} finally {
    for (const child of children) child.kill()
    for (const server of servers) { server.closeAllConnections(); server.close() }
    await Promise.allSettled([one,two].map(actor => presence(room, actor.uid, actor, 'DELETE')))
    await rm(folder, {recursive:true,force:true,maxRetries:8,retryDelay:250})
}
