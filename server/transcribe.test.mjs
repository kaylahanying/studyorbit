import test from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import { mkdtemp, mkdir, writeFile, readFile, readdir, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { loadConfig } from './config.mjs';
import { callProvider } from './provider.mjs';
import { createStudyServer } from './server.mjs';

const speechKey = 'synthetic-speech-credential';
const chatKey = 'synthetic-chat-credential';
const secret = 'synthetic-session-secret-at-least-32-characters';
const invite = 'synthetic-invitation';
const audioMarker = 'synthetic-private-samples';
const transcript = '明天下午复习线性代数。';
const zhipu = 'https://open.bigmodel.cn/api/paas/v4';
const qwen = 'qwen-audio-3.1-asr-flash';
const recognized = text => ({ output: { text, sentence: { text: 'last sentence only' } } });
const credentials = [speechKey, chatKey, secret, invite];

function wav(size = 8044) {
  const data = Buffer.alloc(size);
  data.write('RIFF');
  data.writeUInt32LE(size - 8, 4);
  data.write('WAVEfmt ', 8);
  data.writeUInt32LE(16, 16);
  data.writeUInt16LE(1, 20);
  data.writeUInt16LE(1, 22);
  data.writeUInt32LE(16000, 24);
  data.writeUInt32LE(32000, 28);
  data.writeUInt16LE(2, 32);
  data.writeUInt16LE(16, 34);
  data.write('data', 36);
  data.writeUInt32LE(size - 44, 40);
  data.write(audioMarker, 44);
  return data;
}

async function fixture(t, fetcher, env = {}) {
  const root = await mkdtemp(join(tmpdir(), 'studyorbit-speech-'));
  const assets = join(root, 'web');
  const privateDir = join(root, 'private');
  await mkdir(assets);
  await writeFile(join(assets, 'index.html'), '<title>Speech test</title>');
  const config = { ...loadConfig({
    STUDYORBIT_ASSETS: assets, STUDYORBIT_DATABASE: join(privateDir, 'usage.sqlite'),
    STUDYORBIT_SESSION_SECRET: secret, STUDYORBIT_INVITE_CODE: invite,
    ZHIPU_API_KEY: chatKey, DASHSCOPE_API_KEY: speechKey, ...env,
  }) };
  const app = await createStudyServer(config, { fetcher });
  t.after(async () => { await app.close(); await rm(root, { recursive: true, force: true }); });
  await new Promise(resolve => app.server.listen(0, '127.0.0.1', resolve));
  config.origin = `http://127.0.0.1:${app.server.address().port}`;
  const request = (path, options) => fetch(config.origin + path, options);
  const login = await request('/api/session', {
    method: 'POST', headers: { Origin: config.origin, 'Content-Type': 'application/json' },
    body: JSON.stringify({ inviteCode: invite }),
  });
  assert.equal(login.status, 200);
  const session = await login.json();
  const headers = {
    Origin: config.origin, Cookie: login.headers.get('set-cookie').split(';')[0],
    'X-CSRF-Token': session.csrfToken, 'Content-Type': 'audio/wav', 'X-Audio-Consent': 'once',
    'X-Speech-Model': qwen,
  };
  const submit = (body = wav(), supplied = headers, path = '/api/transcribe') =>
    request(path, { method: 'POST', headers: supplied, body, duplex: 'half' });
  const remaining = async () => (await (await request('/api/session', { headers: { Cookie: headers.Cookie } })).json()).remaining;
  return { session, headers, submit, request, remaining, privateDir };
}

test('Zhipu handles both text operations without receiving DashScope credentials or audio', async () => {
  const config = loadConfig({ ZHIPU_API_KEY: chatKey, DASHSCOPE_API_KEY: speechKey });
  for (const operation of ['extract', 'plan']) {
    const result = operation === 'extract' ? { tasks: [], questions: ['Which subject?'] }
      : { order: ['review'], dependencies: {}, reasons: {}, suggestions: [] };
    const response = await callProvider(config, operation, { context: {} }, {
      fetcher: async (url, options) => {
        assert.equal(url, `${zhipu}/chat/completions`);
        assert.equal(options.headers.Authorization, `Bearer ${chatKey}`);
        assert.equal(JSON.parse(options.body).model, 'glm-5.3-flash');
        assert.ok(!options.body.includes(speechKey) && !options.body.includes('data:audio/'));
        return Response.json({ choices: [{ finish_reason: 'stop', message: { content: JSON.stringify(result) } }] });
      },
    });
    assert.deepEqual(JSON.parse(response.choices[0].message.content), result);
  }
  assert.throws(() => loadConfig({ ZHIPU_API_KEY: chatKey, DASHSCOPE_API_KEY: chatKey }));
  assert.throws(() => loadConfig({ DASHSCOPE_API_KEY: 'key\nextra-header' }));
  assert.throws(() => loadConfig({ DASHSCOPE_API_KEY: speechKey, STUDYORBIT_MODEL: `name-${speechKey}` }));
});

test('Zhipu chat and legacy speech keys cannot enable DashScope uploads or spend quota', async t => {
  let calls = 0;
  const f = await fixture(t, async () => { calls++; }, { DASHSCOPE_API_KEY: '', STUDYORBIT_SPEECH_API_KEY: 'legacy' });
  assert.equal(f.session.configured, true);
  assert.equal(f.session.speechProvider, '');
  assert.equal(f.session.speechModel, '');
  assert.equal((await f.submit()).status, 503);
  assert.equal(calls, 0);
  assert.equal(await f.remaining(), f.session.dailyLimit);
});

test('both WAV duration endpoints reach only Singapore Qwen ASR, with no metadata reflection or recording retained', async t => {
  const received = [];
  const f = await fixture(t, async (url, options) => {
    received.push({ url, options });
    return Response.json({ ...recognized(` \n${transcript}\t`), request_id: speechKey, extra: audioMarker });
  });
  assert.equal(f.session.provider, 'open.bigmodel.cn');
  assert.equal(f.session.speechProvider, 'dashscope-intl.aliyuncs.com');
  assert.equal(f.session.speechModel, qwen);
  for (const credential of credentials) assert.ok(!JSON.stringify(f.session).includes(credential));
  for (const size of [8044, 960044]) {
    const bytes = wav(size);
    const response = await f.submit(bytes);
    assert.equal(response.status, 200);
    assert.equal(response.headers.get('cache-control'), 'no-store');
    assert.deepEqual(await response.json(), { text: transcript });
    const { url, options } = received.shift();
    assert.equal(url, 'https://dashscope-intl.aliyuncs.com/api/v1/services/aigc/multimodal-generation/generation');
    assert.equal(options.method, 'POST');
    assert.equal(options.redirect, 'error');
    assert.equal(options.headers.Authorization, `Bearer ${speechKey}`);
    assert.equal(options.headers['Content-Type'], 'application/json');
    const data = `data:audio/wav;base64,${bytes.toString('base64')}`;
    assert.deepEqual(JSON.parse(options.body), {
      model: qwen, parameters: { format: 'wav', sample_rate: '16000' },
      input: { messages: [{ role: 'user', content: [{ type: 'input_audio', input_audio: { data } }] }] },
    });
  }
  assert.equal(await f.remaining(), f.session.dailyLimit - 2);
  for (const name of await readdir(f.privateDir)) {
    const data = await readFile(join(f.privateDir, name));
    assert.ok(!data.includes(audioMarker) && !data.includes(transcript));
  }
});

test('session, same-origin, CSRF, one-upload consent and separate media boundaries precede dispatch', async t => {
  let calls = 0;
  const f = await fixture(t, async () => { calls++; });
  const { headers, request, submit } = f;
  assert.equal((await request('/api/transcribe')).status, 405);
  assert.equal((await submit(wav(), headers, '/api/transcribe?model=other')).status, 400);
  for (const [name, status] of [['Cookie', 401], ['Origin', 403], ['X-CSRF-Token', 403], ['X-Audio-Consent', 400], ['X-Speech-Model', 400]]) {
    const missing = { ...headers };
    delete missing[name];
    assert.equal((await submit(wav(), missing)).status, status);
  }
  for (const [patch, status] of [
    [{ Origin: 'https://other.invalid' }, 403], [{ 'X-CSRF-Token': 'invalid' }, 403],
    [{ 'X-Audio-Consent': 'always' }, 400], [{ 'Content-Encoding': 'gzip' }, 415],
    [{ 'X-Speech-Model': 'glm-asr-2512' }, 400],
    [{ 'Content-Type': 'audio/mpeg' }, 415], [{ 'Content-Type': 'multipart/form-data' }, 415],
    [{ 'Content-Type': 'application/json' }, 415],
  ]) assert.equal((await submit(wav(), { ...headers, ...patch })).status, status);
  assert.equal((await submit(wav(), headers, '/api/ai')).status, 415);
  const proxy = JSON.stringify({ consent: true, operation: 'transcribe', input: {} });
  assert.equal((await submit(proxy, { ...headers, 'Content-Type': 'application/json' }, '/api/ai')).status, 400);
  assert.equal(await f.remaining(), f.session.dailyLimit);
  assert.equal((await request('/api/session', { method: 'DELETE', headers })).status, 200);
  assert.equal((await submit()).status, 401);
  assert.equal(calls, 0);
});

test('rejects malformed PCM fields, mismatched lengths, partial samples and oversized chunked audio before charging', async t => {
  let calls = 0;
  const f = await fixture(t, async () => { calls++; });
  for (const offset of [0, 4, 8, 12, 16, 20, 22, 24, 28, 32, 34, 36, 40]) {
    const invalid = wav();
    invalid[offset] ^= 0x80;
    assert.equal((await f.submit(invalid)).status, 400, `offset ${offset}`);
  }
  for (const body of [Buffer.alloc(0), wav(8042), wav(8045)]) assert.equal((await f.submit(body)).status, 400);
  // A declared oversize must fail without waiting for any audio bytes.
  const status = await new Promise((resolve, reject) => {
    const req = http.request(`${f.headers.Origin}/api/transcribe`, {
      method: 'POST', headers: { ...f.headers, 'Content-Length': '960046' },
    }, response => {
      response.resume();
      resolve(response.statusCode);
    });
    req.on('error', reject);
    req.setTimeout(2000, () => req.destroy(new Error('Waiting for an oversized body')));
    req.flushHeaders();
  });
  assert.equal(status, 413);
  async function* chunked() { yield wav(960044); yield Buffer.alloc(2); }
  assert.equal((await f.submit(chunked())).status, 413);
  assert.equal(calls, 0);
  assert.equal(await f.remaining(), f.session.dailyLimit);
});

test('an in-flight transcription holds a shared lease; failures cost one request and release it', async t => {
  const started = Promise.withResolvers();
  const finish = Promise.withResolvers();
  let calls = 0;
  t.mock.method(console, 'warn', () => {});
  const f = await fixture(t, async () => {
    if (++calls === 1) {
      started.resolve(true);
      await finish.promise;
      return Response.json({ error: transcript }, { status: 429 });
    }
    return Response.json(recognized(transcript));
  }, { STUDYORBIT_DAILY_LIMIT: '2' });
  const first = f.submit();
  try {
    assert.equal(await Promise.race([started.promise, first]), true);
    const busy = await f.submit();
    assert.equal(busy.status, 429);
    assert.equal((await busy.json()).code, 'busy');
  } finally { finish.resolve(); }
  const limited = await first;
  assert.equal(limited.status, 429);
  assert.equal((await limited.json()).code, 'speech_limit');
  assert.equal(await f.remaining(), 1);
  assert.equal((await f.submit()).status, 200);
  assert.equal((await f.submit()).status, 429);
  assert.equal(calls, 2);
});

test('bounded JSON and UTF-16 transcript validation never echo credentials, upstream errors or audio in diagnostics', async t => {
  const logs = [];
  t.mock.method(console, 'warn', (...args) => logs.push(args));
  const maximum = '\u{20000}'.repeat(4000);
  const replies = [
    () => Response.json(recognized(` ${maximum}\n`)),
    ...['', '  ', 42, null, `${maximum}a`, 'data:audio/wav;base64,abc', ...credentials].map(text => () => Response.json(recognized(text))),
    () => Response.json({ ...recognized(transcript), error: { message: speechKey } }),
    () => Response.json({ ...recognized(transcript), code: 'InvalidParameter', message: speechKey }),
    () => Response.json({ text: transcript }),
    () => Response.json(recognized(transcript), { status: 500 }),
    () => new Response(JSON.stringify(recognized(transcript))),
    () => new Response(Buffer.from([0xff]), { headers: { 'Content-Type': 'application/json' } }),
    () => Response.json(recognized(transcript), { headers: { 'Content-Length': '65537' } }),
    () => Response.json({ ...recognized(transcript), metadata: 'x'.repeat(65536) }),
    () => { throw new Error(`${speechKey} ${transcript} ${audioMarker}`); },
  ];
  let calls = 0;
  const f = await fixture(t, async () => replies[calls++]());
  assert.deepEqual(await (await f.submit()).json(), { text: maximum });
  for (let i = 1; i < replies.length; i++) {
    const response = await f.submit();
    assert.equal(response.status, 502, `reply ${i}`);
    const message = await response.text();
    for (const value of [...credentials, transcript, audioMarker]) assert.ok(!message.includes(value));
  }
  assert.equal(calls, replies.length);
  const logged = JSON.stringify(logs);
  for (const value of [...credentials, transcript, audioMarker, maximum]) assert.ok(!logged.includes(value));
});

test('speech dispatch applies a provider deadline even when the client stays connected', async t => {
  const config = loadConfig({ DASHSCOPE_API_KEY: speechKey });
  t.mock.method(console, 'warn', () => {});
  t.mock.method(AbortSignal, 'timeout', () => AbortSignal.abort());
  const signal = new AbortController().signal;
  await assert.rejects(callProvider(config, 'transcribe', wav(), {
    signal, fetcher: async (_url, options) => options.signal.throwIfAborted(),
  }), error => error.status === 504 && error.code === 'timeout');
  assert.equal(signal.aborted, false);
});
