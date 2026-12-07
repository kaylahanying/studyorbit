import test from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import { mkdtemp, mkdir, writeFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { loadConfig } from './config.mjs';
import { createStudyServer } from './server.mjs';

test('sequential session GET/POST responses reuse a live connection without retries', async t => {
  const root = await mkdtemp(join(tmpdir(), 'studyorbit-connection-'));
  const assets = join(root, 'web');
  await mkdir(assets);
  await writeFile(join(assets, 'index.html'), '<!doctype html><title>Connection fixture</title>');
  const config = { ...loadConfig({
    STUDYORBIT_ASSETS: assets,
    STUDYORBIT_DATABASE: join(root, 'usage.sqlite'),
    STUDYORBIT_SESSION_SECRET: 'connection-test-only-secret-at-least-32-characters',
  }) };
  const app = await createStudyServer(config);
  const agent = new http.Agent({ keepAlive: true, maxSockets: 1 });
  t.after(async () => {
    agent.destroy();
    await app.close();
    await rm(root, { recursive: true, force: true });
  });
  await new Promise(resolve => app.server.listen(0, '127.0.0.1', resolve));
  config.origin = `http://127.0.0.1:${app.server.address().port}`;
  const sockets = new Set();
  let cookie;
  // A bodyless GET used to capture request.complete=false in finally, then
  // destroy a now-complete request on finish, closing the reusable socket.
  async function request(method) {
    const body = method === 'POST' ? JSON.stringify({ inviteCode: '' }) : null;
    return new Promise((resolve, reject) => {
      const req = http.request(`${config.origin}/api/session`, {
        method, agent,
        headers: {
          Origin: config.origin,
          ...(cookie ? { Cookie: cookie } : {}),
          ...(body ? { 'Content-Type': 'application/json', 'Content-Length': Buffer.byteLength(body) } : {}),
        },
      }, res => {
        const chunks = [];
        res.on('data', chunk => chunks.push(chunk));
        res.on('error', reject);
        res.on('end', () => {
          try {
            assert.equal(res.statusCode, 200);
            assert.equal(res.headers.connection, 'keep-alive');
            const value = JSON.parse(Buffer.concat(chunks).toString('utf8'));
            assert.equal(value.authenticated, true);
            cookie = res.headers['set-cookie']?.[0]?.split(';')[0] ?? cookie;
            resolve();
          } catch (error) { reject(error); }
        });
      });
      req.on('socket', socket => sockets.add(socket));
      req.on('error', reject);
      req.setTimeout(2000, () => req.destroy(new Error('Session request timed out')));
      req.end(body);
    });
  }
  for (const method of ['GET', 'POST', 'GET', 'POST', 'GET', 'POST']) {
    await request(method);
  }
  assert.equal(sockets.size, 1, 'normal GET/POST traffic must not silently reconnect');
});
