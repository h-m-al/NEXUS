// Disposable data only. No network connection and no access to real accounts.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { spawnSync } from 'node:child_process'
import { mkdtemp, readFile, mkdir, stat, rm, writeFile, lstat } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { fileURLToPath } from 'node:url'
import { join } from 'node:path'
import { generate, parse, scope } from './classroom.mjs'

const script = fileURLToPath(new URL('./classroom.mjs', import.meta.url))
const invoke = (args, env = {}) => spawnSync(process.execPath,[script,...args],
  {env:{...process.env,...env},encoding:'utf8',timeout:10000})
async function work(t) {
  const folder = await mkdtemp(join(tmpdir(), 'nexus private test '))
  t.after(() => rm(folder,{recursive:true,force:true}))
  return folder
}
function checkPublic(output) {
  assert.doesNotMatch(output.stdout + output.stderr, /@example|N7[-_a-zA-Z0-9]{20}|secret-message/)
}
test('fresh exports have unrelated identities and distinct passwords', () => {
  const a = parse(generate()), b = parse(generate())
  assert.deepEqual(Object.keys(a),['player','teammate','coach','moderator'])
  const vals = [...Object.values(a),...Object.values(b)]
  assert.equal(new Set(vals.map(v=>v.password)).size, 8)
  assert.equal(new Set(vals.map(v=>v.email)).size, 8)
})
test('the same block can be used in a Windows or Mac text README', () => {
  const block = generate()
  const readme='\uFEFF1. App name\nNEXUS\n7. Test accounts\n'+block+'\n'
  for(const raw of [readme,readme.replaceAll('\n','\r\n')]) {
    const a = parse(raw), b = parse(block)
    assert.ok(JSON.stringify(a)===JSON.stringify(b))
  }
})
test('rejects absent, truncated, swapped, duplicate or mixed account blocks', () => {
  const a = generate(), b = generate()
  const lines=a.trim().split('\n'), [marker,player,mate,coach,admin]=lines
  for(const value of ['',a+a,lines.slice(0,4).join('\n'),[marker,mate,player,coach,admin].join('\n'),
    a.replace(coach,b.split('\n')[3]),a.replace('moderator@','player@'),a.replace('Admin','Player'),
    a.replace('example.test','example.org'),a.replace(' | ',' | 2 | '),
    a.replace(parse(a).coach.password,parse(a).player.password)]) {
    assert.throws(()=>parse(value),/account block/)
  }
})
test('no cloud account, custom host or credential override', () => {
  scope({})
  scope({ GCLOUD_PROJECT:'demo-nexus',FIREBASE_AUTH_EMULATOR_HOST:'127.0.0.1:9099' })
  for(const name of ['GCLOUD_PROJECT','GOOGLE_CLOUD_PROJECT','FIREBASE_PROJECT_ID','NEXUS_FIREBASE_PROJECT_ID',
    'FIREBASE_AUTH_EMULATOR_HOST','FIRESTORE_EMULATOR_HOST','FIREBASE_DATABASE_EMULATOR_HOST',
    'GOOGLE_APPLICATION_CREDENTIALS','NEXUS_DEMO_ACCOUNTS_FILE']) assert.throws(()=>scope({[name]:'other'}))
})
test('writes a private file once, including in a path with spaces', async t => {
  const file=join(await work(t),'demo access.txt')
  const out=invoke(['create', file])
  assert.equal(out.status,0)
  checkPublic(out)
  const before=await readFile(file,'utf8')
  assert.ok(parse(before).coach)
  if(process.platform!=='win32') assert.equal((await stat(file)).mode & 0o077,0)
  const again=invoke(['create', file])
  assert.equal(again.status,1)
  checkPublic(again)
  assert.ok((await readFile(file,'utf8'))===before)
})
test('refuses destinations inside a Git worktree and any source tree', async t => {
  const folder=await work(t)
  await writeFile(join(folder,'.git'),'gitdir: dummy')
  await mkdir(join(folder,'inner'))
  for(const file of [join(folder,'inner','creds.txt'), fileURLToPath(new URL('../NEVER-WRITE.txt',import.meta.url))]){
    const result=invoke(['create',file])
    assert.equal(result.status,1)
    await assert.rejects(lstat(file),{code:'ENOENT'})
    checkPublic(result)
  }
})
test('bad inputs do not disclose data or trigger a seed',async t=>{
  const file=join(await work(t),'access.txt')
  await writeFile(file,'secret-message',{mode:0o600})
  for(const args of [['seed',file],['delete',file],['create',file,'secret-message'],['seed','https://example.test/']]){
    const result=invoke(args)
    assert.equal(result.status,1)
    checkPublic(result)
  }
})
