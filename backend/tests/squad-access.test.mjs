import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import { test } from 'node:test'
import { checkEnvironment, presence, user, voiceSignal, write } from './client.mjs'
import { syncSquadLounges } from '../tools/sync-squad-lounges.mjs'

async function roomRequest(path, actor, method = 'GET', value) {
  const url = new URL('http://127.0.0.1:9000/squadLounges/voice-rl-rotations/' + path + '.json')
  url.searchParams.set('ns', 'demo-nexus-default-rtdb')
  if (actor) url.searchParams.set('auth', actor.token)
  const response = await fetch(url, { method, redirect: 'error', signal: AbortSignal.timeout(5000),
    headers: { 'Content-Type': 'application/json' }, body: value === undefined ? undefined : JSON.stringify(value) })
  return { status: response.status, value: await response.json() }
}
const denied = response => assert.ok([401, 403].includes(response.status), 'Expected denial, got ' + response.status)
const ok = response => assert.equal(response.status, 200)

test('legacy seats gain protected lounge access and waiters gain it only on promotion', async () => {
  checkEnvironment()
  const [first, second, third, waiter, other] = await Promise.all(Array.from({ length: 5 }, () => user()))
  const path = 'squadRosters/rl-rotations'
  const room = 'voice-rl-rotations'
  const pair = randomUUID()
  // Start with the original members-only document and normal end-user writes.
  const members = [first.uid, second.uid, third.uid]
  ok(await write(path, first, { members: [first.uid] }))
  ok(await write(path, second, { members: members.slice(0, 2) }))
  ok(await write(path, third, { members }))
  ok(await write(path, waiter, { members, waiting: [waiter.uid] }))
  ok(await write(path, other, { members, waiting: [waiter.uid, other.uid] }))
  denied(await write(path, other, { members, waiting: [other.uid, waiter.uid] }))
  denied(await write(path, other, { members, waiting: [other.uid] }))
  denied(await write(path, first, { members: [second.uid, third.uid, other.uid], waiting: [waiter.uid] }))
  await syncSquadLounges()

  denied(await roomRequest('members/' + waiter.uid, waiter, 'PUT', true))
  denied(await roomRequest('presence', waiter))
  denied(await roomRequest('presence/' + waiter.uid, waiter, 'PUT', true))
  denied(await presence(room, waiter.uid, waiter, 'PUT', true))
  ok(await roomRequest('presence/' + first.uid, first, 'PUT', true))
  ok(await roomRequest('presence/' + second.uid, second, 'PUT', true))
  denied(await voiceSignal(room, first, waiter, first, { session: pair, state: 'ready' }))
  ok(await voiceSignal(room, first, second, first, { session: pair, state: 'ready' }))
  ok(await voiceSignal(room, first, second, second))

  const promoted = [second.uid, third.uid, waiter.uid]
  ok(await write(path, first, { members: promoted, waiting: [other.uid] }))
  await syncSquadLounges()
  denied(await roomRequest('presence', first))
  assert.equal((await roomRequest('presence/' + first.uid, first)).value, null)
  denied(await voiceSignal(room, first, second, second))
  ok(await roomRequest('presence/' + waiter.uid, waiter, 'PUT', true))
  const publicRoom = 'public-' + randomUUID()
  ok(await presence(publicRoom, first.uid, first, 'PUT', true))
  ok(await presence(publicRoom, first.uid, first, 'DELETE'))

  ok(await write(path, other, { members: promoted, waiting: [] }))
  ok(await write(path, second, { members: [third.uid, waiter.uid] }))
  ok(await write(path, third, { members: [waiter.uid] }))
  ok(await write(path, waiter, { members: [] }))
  await syncSquadLounges()
})


test('a custom listing reserves its real owner seat and rejects orphan or invalid creation', async () => {
  checkEnvironment()
  const [owner, peer] = await Promise.all([user(), user()])
  const id = 'squad-' + randomUUID()
  const listing = { ownerUID: owner.uid, title: 'Late rotations', goal: 'Practise quick trades', game: 'VALORANT',
    rank: 'Gold', language: 'Arabic', style: 'Competitive', capacity: 2 }
  const prefix = 'projects/demo-nexus/databases/(default)/documents/'
  async function create(actor, data, firstSeat, squadID = id) {
    const fields = Object.fromEntries(Object.entries(data).map(([key, value]) =>
      [key, typeof value === 'number' ? { integerValue: String(value) } : { stringValue: value }]))
    const writes = [
      { update: { name: prefix + 'squadListings/' + squadID, fields }, currentDocument: { exists: false } },
      { update: { name: prefix + 'squadRosters/' + squadID,
        fields: { members: { arrayValue: { values: [{ stringValue: firstSeat }] } } } }, currentDocument: { exists: false } }
    ]
    return fetch('http://127.0.0.1:8080/v1/projects/demo-nexus/databases/(default)/documents:commit', {
      method: 'POST', redirect: 'error', headers: { 'Content-Type': 'application/json', Authorization: 'Bearer ' + actor.token },
      body: JSON.stringify({ writes })
    })
  }
  denied(await write('squadListings/' + id, owner, listing))
  denied(await write('squadRosters/' + id, owner, { members: [owner.uid] }))
  denied(await create(peer, listing, owner.uid))
  denied(await create(owner, listing, peer.uid))
  denied(await create(owner, { ...listing, capacity: 17 }, owner.uid))
  denied(await create(owner, { ...listing, game: 'Unlisted' }, owner.uid))
  ok(await create(owner, listing, owner.uid))
  denied(await write('squadListings/' + id, owner, { ...listing, capacity: 16 }))
  denied(await presence('voice-' + id, peer.uid, peer, 'PUT', true))
  ok(await write('squadRosters/' + id, owner, { members: [] }))

  const mw4 = 'squad-' + randomUUID()
  denied(await create(peer, { ...listing, game: 'MW4' }, owner.uid, mw4))
  ok(await create(owner, { ...listing, game: 'MW4' }, owner.uid, mw4))
  ok(await write('squadRosters/' + mw4, owner, { members: [] }))
})

test('MW4 is valid on the account owner’s profile and preferences without admitting arbitrary tags or peer edits', async () => {
  checkEnvironment()
  const [owner, peer] = await Promise.all([user(), user()])
  for (const [collection, field, data] of [
    ['gamerProfiles', 'featuredGame', { handle: 'NightCrew', bio: '', rank: 'Gold', language: 'English', style: 'Casual' }],
    ['privatePreferences', 'favouriteGame', { personalized: true, discoverable: false, acceptsMessages: false }]
  ]) {
    const path = collection + '/' + owner.uid
    denied(await write(path, owner, { ...data, [field]: 'Unlisted' }))
    ok(await write(path, owner, { ...data, [field]: 'MW4' }))
    denied(await write(path, peer, { ...data, [field]: 'VALORANT' }))
  }
})
