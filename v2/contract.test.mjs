import {test} from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
const read=n=>readFileSync(new URL(n,import.meta.url),'utf8');
const sql=read('schema.sql'), app=read('app.js'), html=read('index.html');
test('database contract requires independent review and assessments',()=>{assert.match(sql,/enable row level security/);assert.match(sql,/Linked reviewer only/);assert.match(sql,/Pass both DPP and test first/);assert.match(sql,/Upload evidence first/);assert.match(sql,/revoke all on public.study_tasks/);assert.match(sql,/for update of t/);});
test('private evidence and revocable access contract',()=>{assert.match(sql,/study-evidence',false/);assert.match(sql,/t.evidence=storage.objects.name/);assert.match(sql,/public.unlink/);});
test('unconfigured app fails closed and has no OpenAI key dependency',()=>{assert.match(app,/Cloud setup required/);assert.doesNotMatch(app,/api\.openai\.com/);assert.match(html,/Automatic chat response retrieval is not connected/);});
test('signed-out session and account-scoped reminders',()=>{assert.match(app,/auth.getSession/);assert.match(app,/study-last-reminder/);});
