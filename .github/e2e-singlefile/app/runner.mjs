import { createServer } from 'node:http';
import { run } from 'e2e/runner';
import { web } from '@e2e-dev/web';

const HTML = `<!doctype html><meta charset="utf-8"><title>e2e single-file smoke</title>
<button>Deploy</button><p data-testid="status">idle</p>
<script>document.querySelector('button').addEventListener('click', () => {
  document.querySelector('p').textContent = 'deployed';
});</script>`;

const appDir = new URL('.', import.meta.url).pathname;
const port = Number(process.env.EVOQA_PORT ?? 4281);
const url = process.argv[2] ?? process.env.EVOQA_URL ?? `http://127.0.0.1:${port}/`;

let server;
if (process.argv[2] === undefined && process.env.EVOQA_URL === undefined) {
  server = createServer((_req, res) => {
    res.writeHead(200, { 'content-type': 'text/html' });
    res.end(HTML);
  }).listen(port, '127.0.0.1');
  await new Promise((resolve) => server.once('listening', resolve));
}

const result = await run({
  cwd: appDir,
  config: {
    projectId: 'dev.evoqa.singlefile',
    tests: process.env.EVOQA_TESTS ?? 'tests/smoke.e2e.ts',
    targets: [{ name: 'web', engine: web({ app: { url } }) }],
    reporters: ['list'],
    cache: process.env.EVOQA_CACHE ?? 'read-only',
  },
});

const report = result.report?.run ?? {};
const summary = report.summary ?? {};
process.stdout.write(`${JSON.stringify({
  runtime: `node ${process.version}`,
  binary: process.execPath,
  url,
  status: result.status,
  exitCode: result.exitCode,
  reportRunStatus: report.status,
  discovered: summary.discovered,
  executed: summary.executed,
  passed: summary.passed,
  failed: summary.failed,
  modelTokens: report.usage?.modelTokens,
}, null, 1)}\n`);
server?.close();
process.exit(result.exitCode);
