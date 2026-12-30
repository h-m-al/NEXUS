import test from 'node:test'
import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import { checkEnvironment, user, write, read, erase, list } from './client.mjs'

checkEnvironment()
const ok = async p => assert.equal((await p).status,200)
const deny = async p => assert.equal((await p).status,403)
const mailbox = a => 'mailboxes/' + a.uid
const enter = a => write(mailbox(a),a,{active:true})
const invite = (from,to) => ({senderUID:from.uid,recipientUID:to.uid,accepted:false})
const path = (from,to) => 'playerInvites/'+from.uid+'~'+to.uid
const send = (from,to) => write('directMessages/'+randomUUID(),from,
    {senderUID:from.uid, recipientUID:to.uid, body:'Meet for a game?'}, {timestamp:'sentAt'})

test('only the recipient can accept and grant friends-only contact, in either invitation direction', async () => {
  const a = await user(), b = await user(), c = await user()
  await Promise.all([a,b,c].map(actor => ok(enter(actor))))
  for (const actor of [a,b]) {
    await ok(write('privatePreferences/'+actor.uid,actor,{personalized:true,discoverable:true,acceptsMessages:true}))
    const privacy = mailbox(actor)+'/privacy/friends'
    await ok(write(privacy,actor,{messages:true,profile:true}))
    await deny(write(privacy,c,{messages:false,profile:false}))
    await deny(read(privacy,c))
  }
  await deny(send(a,b)); await deny(send(b,a))
  const id = path(a,b), fields = invite(a,b)
  await deny(write(id,c,fields))
  await deny(write(id,a,{...fields,accepted:true}))
  await deny(write(id,a,{...fields,unknown:'extra'}))
  await deny(write(path(a,a),a,invite(a,a)))
  await ok(write(id,a,fields))
  await deny(write(path(b,a),b,invite(b,a)))
  await deny(read(id,c)); await deny(list('playerInvites',c))
  await deny(send(a,b)); await deny(send(b,a))
  await deny(write(id,a,{...fields,accepted:true}))
  await deny(write(id,c,{...fields,accepted:true}))
  await deny(write(id,b,{...fields,senderUID:c.uid,accepted:true}))
  await ok(write(id,b,{...fields,accepted:true}))
  await ok(send(a,b)); await ok(send(b,a))
  await deny(write(id,b,fields))
  await deny(erase(id,c))
  const block = mailbox(a)+'/blocked/'+b.uid
  await ok(write(block,a,{blocked:true}))
  await deny(list(mailbox(a)+'/blocked',b))
  await deny(send(a,b)); await deny(send(b,a))
  await ok(erase(id,b))
  await deny(write(id,a,fields))
  await ok(erase(block,a))
  await deny(send(b,a))
})

test('only the owner may clear their conversation view and the cutoff must be server time', async () => {
  const a = await user(),b = await user()
  const doc = mailbox(a)+'/cleared/'+b.uid
  await deny(write(doc,b,{}, {timestamp:'clearedAt'}))
  await deny(write(doc,a,{clearedAt:'2099-01-01'}))
  await ok(write(doc,a,{}, {timestamp:'clearedAt'}))
  await ok(read(doc,a))
  await deny(read(doc,b)); await deny(list(mailbox(a)+'/cleared',b))
  await deny(erase(doc,b))
})
