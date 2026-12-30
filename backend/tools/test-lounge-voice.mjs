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
const teardownRounds = process.argv.includes('--exercise-teardown') ? 20 : 0
const room = (squad ? 'voice-squad-' : 'sound-') + randomUUID()
const presence = squad ? squadPresence : publicPresence
const folder = await mkdtemp(join(tmpdir(), 'nexus-audio-test-'))
const [one, two] = await Promise.all([user(), user()])
const children = []
const servers = []
const reports = new Map()
const actions = new Map()
const explicitLeaves = new Map()
const nativeStates = new Map()
const failures = []
const run = promisify(execFile)
const executable = join(folder, process.platform === 'win32' ? 'review.exe' : 'review')
const project = fileURLToPath(new URL('../../', import.meta.url))
const check = async response => { assert.equal(response.status, 200); return response.body }

// Only test code analyses the decoded remote track. The app never records or inspects speech.
const instrumentation = `
// Observe timer lifetimes without changing callbacks, cadence or media events.
const outstandingTimers = new Set();
const nativeSet = window.setInterval.bind(window), nativeClear = window.clearInterval.bind(window);
window.setInterval = (...args) => {
    const id = nativeSet(...args);
    outstandingTimers.add(id);
    return id;
};
window.clearInterval = id => { outstandingTimers.delete(id); nativeClear(id); };
window.webkit = {messageHandlers:{loungeVoice:{postMessage: async message => {
    const res = await fetch("signal", {method:"POST",body:JSON.stringify(message)});
    if (!res.ok) throw Error("Room access ended.");
    return res.json();
}}}};
addEventListener("load", async () => {
    let observedPeer, observedChannel, inputs = [];
    let analyser, context, lastStream, microphoneRequests = 0, dockedNow = false, triedOffscreen = false, delayedTrack;
    let muteConfirmed = false;
    // Trigger the permission-denied branch once. All successful captures still use the browser's audio device.
    const capture = navigator.mediaDevices.getUserMedia.bind(navigator.mediaDevices);
    navigator.mediaDevices.getUserMedia = async constraints => {
        microphoneRequests++;\n        if (sessionStorage.getItem("denyNext")) {
            sessionStorage.removeItem("denyNext");
            throw new DOMException("Denied by fixture","NotAllowedError");
        }
        const stream = await capture(constraints);
        inputs.push(...stream.getAudioTracks());
        if (sessionStorage.getItem("delayInput")) {
            sessionStorage.removeItem("delayInput");
            delayedTrack = stream.getAudioTracks()[0];
            await new Promise(done => setTimeout(done, 500));
        }
        return stream;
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
        if (!stream && context) { await context.close(); context = analyser = undefined; }
        if (pc) observedPeer = pc;
        if (controlChannel) observedChannel = controlChannel;
        const mic = document.getElementById("mic"), sound = document.getElementById("deafen");
        const data = {microphoneRequests, dockedNow, triedOffscreen, muteConfirmed,
            action:mic.textContent.trim(), soundAction:sound.textContent.trim(),
            described:[mic,sound].every(b => !b.hasAttribute("aria-pressed") && b.getAttribute("aria-describedby")==="selfState"),
            trackEnabled:inputs.some(track => track.readyState === "live" && track.enabled),
            noticeFocused:document.activeElement === document.getElementById("status"),
            activeTimers: outstandingTimers.size, liveInputs: inputs.filter(t => t.readyState === "live").length,
            remoteEnded: !!lastStream && lastStream.getAudioTracks().every(t => t.readyState === "ended"),
            peerClosed: observedPeer?.connectionState === "closed",
            channelClosed: observedChannel?.readyState === "closed",
            detached: !stream && !context && !pc && !sender && !controlChannel && !microphone,
            delayedEnded:delayedTrack?.readyState === "ended", transmitting:mic.dataset.transmitting === "true",
                      highlighted:document.getElementById("selfState").closest(".card").classList.contains("transmitting"),
                      status:document.getElementById("status").textContent, input:document.getElementById("selfState").textContent,
                      hint:document.getElementById("hint").textContent, remote:document.getElementById("peerState").textContent, returnTime:document.querySelector("#status time")?.dateTime, confirming:document.getElementById("leaveDialog").open, deaf:audio.muted, icons:[...document.images].every(img => img.complete && img.naturalWidth > 0), hz, peak, receiving:Boolean(stream)};
        const res = await fetch("result", {method:"POST",body:JSON.stringify(data)});
        const action = await res.json();
        if (action === 'listenOnly') { sessionStorage.setItem("denyNext","1"); document.getElementById("join").click(); }
        else if (action === 'dock') { dockedNow = window.nexusDock(true, true); }
        else if (action === 'undock') { dockedNow = !window.nexusDock(false, false); }
        else if (action === 'tryHidden') { document.getElementById("mic").click(); triedOffscreen = true; }
        else if (action === 'dockDuringCapture') {
            sessionStorage.setItem("delayInput","1");
            document.getElementById("mic").click();
            dockedNow = window.nexusDock(true, false);
        }
        else if (action === 'quickMute') {
            const first = window.nexusQuickMute(), second = window.nexusQuickMute();
            muteConfirmed = first === true && second === true;
        }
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
            if (/^nexus-voice-(mic|mic-off|headphones|deaf|leave|confirm-leave)\.svg$/.test(path)) {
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
            if (data.op === 'setup') {
                nativeStates.delete(actor)
                res.end(JSON.stringify({room,label:'Member',offerer:actor.uid < peer.uid,nativeControl:true})); return
            }
            if (data.op === 'audioState') {
                if (!['Muted','Mic on','Listen-only','Deafened','Stopped','Connecting','Starting mic'].includes(data.state) ||
                    !Number.isSafeInteger(data.revision)) { res.writeHead(400).end(); return }
                if (data.revision > (nativeStates.get(actor)?.revision ?? 0)) nativeStates.set(actor,data)
                res.end('true'); return
            }
            if (data.op === 'suspensionEnd') {
                const deadline = await loungeSuspension(actor.uid, actor)
                res.end(JSON.stringify(deadline.status === 200 ? deadline.body : null)); return
            }
            let reply
            if (data.op === 'leave') {
                explicitLeaves.set(actor, (explicitLeaves.get(actor) ?? 0) + 1)
                reply = await presence(room, actor.uid, actor, 'DELETE')
            }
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
        join(project,'NEXUS/Platform/Core/SharingSafety.swift'),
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
    await until('both peers connect muted', (a,b) => [a,b].every(x => x.status.startsWith('Live') && x.input === 'Muted' && quiet(x) && x.described && x.action === 'Unmute' && !x.trackEnabled))
    actions.set(one,'mic'); actions.set(two,'mic')
    await until('active guidance never asks a transmitting speaker to unmute', (a,b) =>
        [a,b].every(x => x.transmitting && x.hint.startsWith('Mute to stop')))
    await until('each decodes the other microphone frequency', (a,b) => hears(a,960) && hears(b,480))
    await until('both transmitting indicators reflect live audio', (a,b) => [a,b].every(x => x.transmitting && x.highlighted && x.input === 'Mic on' && x.described && x.action === 'Mute' && x.trackEnabled))
    actions.set(one,'mic')
    await until('muting one silences only its outgoing audio', (a,b) => a.input === 'Muted' && b.remote === 'Muted' && quiet(b) && hears(a,960))
    await until('mute clears only the local transmitting indicator', (a,b) => !a.transmitting && !a.highlighted && b.transmitting)
    actions.set(one,'mic')
    await until('unmuting restores both directions', (a,b) => hears(a,960) && hears(b,480))
    await until('bridge reports both microphone states', () => nativeStates.get(one)?.state === 'Mic on' && nativeStates.get(two)?.state === 'Mic on')
    actions.set(one,'dock')
    await until('minimising keeps a confirmed live mic visible to the bridge', (a,b) =>
        a.dockedNow && a.transmitting && nativeStates.get(one)?.state === 'Mic on' && hears(b,480))
    actions.set(one,'quickMute')
    await until('repeated minimized mute never reopens input', (a,b) => nativeStates.get(one)?.state === 'Muted' && a.input === 'Muted' && !a.transmitting && b.remote === 'Muted' && quiet(b) && hears(a,960) && !a.trackEnabled && a.muteConfirmed)
    actions.set(one,'tryHidden')
    await until('a hidden mic control cannot unmute', (a,b) => a.triedOffscreen && a.dockedNow && !a.transmitting && quiet(b))
    actions.set(one,'undock')
    await until('expanding the dock keeps the microphone muted', (a,b) => !a.dockedNow && !a.transmitting && quiet(b))
    actions.set(one,'mic')
    await until('explicit unmute required after quick mute', (a,b) => hears(a,960) && hears(b,480))
    actions.set(two,'deafen')
    await until('deafened guidance names both disabled paths', (a,b) =>
        b.deaf && b.hint.includes('Playback and microphone are off') && b.hint.includes('Undeafen'))
    await until('deafen silences playback and outgoing audio', (a,b) => b.deaf && b.input === 'Deafened' && a.remote === 'Deafened' && quiet(a) && b.described && b.soundAction === 'Undeafen' && !b.trackEnabled)
    actions.set(two,'deafen')
    await until('undeafen returns to muted guidance', (a,b) =>
        !b.deaf && b.input === 'Muted' && b.hint.includes('Unmute'))
    await until('undeafen restores listening only', (a,b) => !b.deaf && b.input === 'Muted' && !b.transmitting && a.remote === 'Muted' && quiet(a) && hears(b,480))
    actions.set(two,'deafen')
    await until('deafen remains available after recovery', (a,b) => b.deaf && b.input === 'Deafened' && quiet(a))
    actions.set(two,'leave')
    await until('leaving asks for confirmation', (a,b) => b.confirming && b.receiving)
    actions.set(two,'stay')
    await until('staying keeps the call connected', (a,b) => !b.confirming && b.status.startsWith('Live') && a.receiving)
    actions.set(two,'leave')
    await until('leave can be confirmed after staying', (a,b) => b.confirming)
    actions.set(two,'confirmLeave')
    await until('leaving releases both audio streams', (a,b) => !a.receiving && !b.receiving && b.status === 'You left the lounge.')
    const released = (a,b) => [a,b].every(x => x.detached && x.activeTimers === 0 && x.liveInputs === 0 &&
        x.microphoneRequests === 1 && x.remoteEnded && x.peerClosed && x.channelClosed && !x.transmitting) &&
        nativeStates.get(one)?.state === 'Stopped' && nativeStates.get(two)?.state === 'Stopped'
    await until('closing both peers releases inputs, receivers, control channels and timers', released)
    const members = await check(await presence(room, null, one))
    assert.deepEqual(members, {[one.uid]:true})
    console.log('PASS leaving also removed the departing room member')
    for (let index = 1; index <= teardownRounds; index++) {
        // Reopen the actual bundled clients. One authenticated member renews
        // the missing seat and both start a completely fresh direct call.
        const step = 'reconnect cycle ' + index + ' / '
        await check(await presence(room, two.uid, two, 'PUT', true))
        assert.deepEqual(await check(await presence(room, null, one)), {[one.uid]:true,[two.uid]:true})
        actions.set(one,'reopen'); actions.set(two,'reopen')
        await until(step+'idle without capture', (a,b) => [a,b].every(x => x.status==='Ready to join voice' &&
            x.microphoneRequests===0 && x.activeTimers===0 && x.detached))
        actions.set(one,'join'); actions.set(two,'join')
        await until(step+'two muted peers', (a,b) => [a,b].every(x => x.status.startsWith('Live') &&
            x.activeTimers===2 && x.microphoneRequests===1 && x.liveInputs===1 && x.input==='Muted' && quiet(x)))
        actions.set(one,'mic'); actions.set(two,'mic')
        await until(step+'two measured tones', (a,b) => hears(a,960) && hears(b,480) && a.transmitting && b.transmitting)
        actions.set(two,'leave')
        await until(step+'explicit confirmation', (a,b) => b.confirming && b.receiving && a.receiving)
        actions.set(two,'confirmLeave')
        await until(step+'all media and timers released', (a,b) => released(a,b) && b.status==='You left the lounge.')
        assert.deepEqual(await check(await presence(room, null, one)), {[one.uid]:true})
    }
    if (teardownRounds > 0) console.log('PASS 20 authenticated reconnects with exactly one remaining room member each time')
    await check(await presence(room, two.uid, two, 'PUT', true))
    actions.set(one,'reopen'); actions.set(two,'reopen')
    await until('both members can reopen after leaving', (a,b) => a.status === 'Ready to join voice' && b.status === a.status && a.icons && b.icons)
    actions.set(one,'join'); actions.set(two,'listenOnly')
    await until('denied microphone has actionable listener help', (a,b) =>
        b.input === 'Listen-only' && b.hint.includes('access is off') && b.hint.includes('Enable mic'))
    await until('denied microphone rejoins listen-only', (a,b) => a.status.startsWith('Live') && a.input === 'Muted' && b.input === 'Listen-only' && a.remote === 'Listen-only')
    actions.set(one,'mic')
    await until('listen-only hears the other speaker and sends silence', (a,b) => hears(b,480) && quiet(a))
    actions.set(two,'mic')
    await until('both directions work after rejoining', (a,b) => hears(a,960) && hears(b,480))
    // A user can listen without even requesting permission. Test that path
    // separately from the explicit denial branch above, with a fresh web view.
    actions.set(one,'reopen'); actions.set(two,'reopen')
    await until('both members return to the choice of voice mode', (a,b) =>
        a.status === 'Ready to join voice' && b.status === a.status && !a.microphoneRequests && !b.microphoneRequests)
    actions.set(one,'listen'); actions.set(two,'join')
    await until('Listen only requests no capture on either initial offer or answer', (a,b) =>
        a.status.startsWith('Live') && b.status.startsWith('Live') && a.input === 'Listen-only' &&
        a.microphoneRequests === 0 && b.microphoneRequests === 1 && !a.transmitting && b.remote === 'Listen-only')
    actions.set(two,'mic')
    await until('explicit listener can hear without requesting a microphone', (a,b) => hears(a,960) && quiet(b) && a.microphoneRequests === 0)
    actions.set(one,'mic')
    await until('enabling from listen-only acquires one input and restores two-way voice',
        (a,b) => a.microphoneRequests === 1 && hears(a,960) && hears(b,480))
    actions.set(one,'reopen'); actions.set(two,'reopen')
    await until('new permission test starts with two fresh clients', (a,b) =>
        a.status === 'Ready to join voice' && b.status === a.status && !a.microphoneRequests && !b.microphoneRequests)
    actions.set(one,'listen'); actions.set(two,'join')
    await until('fresh listener can choose an input', (a,b) =>
        a.status.startsWith('Live') && b.status.startsWith('Live') && a.input === 'Listen-only' && !a.microphoneRequests)
    actions.set(one,'dockDuringCapture')
    await until('a delayed input granted after minimising stops without sending', (a,b) =>
        a.dockedNow && a.delayedEnded && a.microphoneRequests === 1 && a.input === 'Listen-only' &&
        !a.transmitting && quiet(b) && nativeStates.get(one)?.state === 'Listen-only')
    actions.set(one,'undock')
    await until('returning after a cancelled capture still requires consent', (a,b) =>
        !a.dockedNow && a.input === 'Listen-only' && !a.transmitting && quiet(b))
    actions.set(one,'mic'); actions.set(two,'mic')
    await until('both peers explicitly restore live audio before moderation', (a,b) =>
        a.microphoneRequests === 2 && hears(a,960) && hears(b,480))
    const priorLeaves = explicitLeaves.get(two) ?? 0
    actions.set(two,'leave')
    await until('Leave is open over measured live voice before moderation', (a,b) =>
        b.confirming && b.transmitting && b.trackEnabled && hears(a,960))
    const decision = await run(executable, ['review'], {env,timeout:45000})
    const deadline = Number(decision.stdout.trim())
    assert.ok(Number.isSafeInteger(deadline) && deadline > Date.now())
    console.log('PASS the player report and moderator decision produced a seven-day receipt through the Swift app services')
    await until('an active suspension cuts both streams', (a,b) => !a.receiving && !b.receiving && !a.status.startsWith('Live') && !b.status.startsWith('Live'))
    await until('only the suspended member sees the return time from the moderator decision',
        (a,b) => !a.returnTime && Date.parse(b.returnTime) === deadline && b.status.includes('suspended'))
    await until('suspension dismisses a stale choice and focuses the notice without an implicit leave', (a,b) =>
        (explicitLeaves.get(two) ?? 0) === priorLeaves && !b.confirming && b.noticeFocused && !b.trackEnabled && b.liveInputs === 0 && b.detached &&
        b.status.includes('suspended from lounges') && Date.parse(b.returnTime) === deadline)
    actions.set(two,'leave')
    await until('suspended member can still choose to leave', (a,b) => b.confirming)
    actions.set(two,'confirmLeave')
    await until('suspended member left the room', (a,b) => b.status === 'You left the lounge.' && explicitLeaves.get(two) === priorLeaves+1)
    const denied = await run(executable, ['rejoin'], {env,timeout:15000})
    assert.equal(Number(denied.stdout.trim()), deadline)
    console.log('PASS a fresh Join returns the same deadline as the live interruption and the receipt')

} finally {
    for (const child of children) child.kill()
    for (const server of servers) { server.closeAllConnections(); server.close() }
    await Promise.allSettled([one,two].map(actor => presence(room, actor.uid, actor, 'DELETE')))
    await rm(folder, {recursive:true,force:true,maxRetries:8,retryDelay:250})
}
