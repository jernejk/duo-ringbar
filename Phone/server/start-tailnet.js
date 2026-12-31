import { readFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { tailnetServer } from './tailnet.js';
import { delivery } from './monitor.js';

const path = resolve(process.argv[2]);
const config = JSON.parse(readFileSync(path, 'utf8'));
if (!Number.isInteger(config.port) || config.port < 1024 || config.port > 65535) throw new Error('Invalid local port.');
const directory = dirname(path);
let push;
if (config.push?.enabled) {
  const keys = JSON.parse(readFileSync(resolve(directory, 'phone-vapid.json'), 'utf8'));
  push = await delivery({ enabled: true, subject: config.origin, publicKey: keys.publicKey },
    { RINGBAR_VAPID_PRIVATE_KEY: keys.privateKey });
}
tailnetServer(config, directory, push).listen(config.port, '127.0.0.1');
