import { readFile } from 'node:fs/promises';
import { dirname, join } from 'node:path';
import { phoneServer } from './http.js';
import { createHub } from './hub.js';
import { machineConfig, delivery } from './monitor.js';

let hub;
const file = process.env.RINGBAR_PHONE_CONFIG;
if (file) {
  try {
    const config = JSON.parse(await readFile(file, 'utf8'));
    const machines = machineConfig(config.machines, process.env);
    const push = await delivery(config.push, process.env);
    hub = createHub({ origin: config.origin, secret: process.env.RINGBAR_PHONE_TOKEN,
      stateFile: join(dirname(file), 'phone-state.json'), machines, push });
    if (push) {
      const poll = () => hub.tick().catch(() => console.error('Could not complete a monitor check.'));
      setInterval(poll, 60000);
      poll();
    }
  } catch {
    console.error('Check the private RingBar phone configuration, credentials and state file.');
    process.exit(1);
  }
}
phoneServer(hub).listen(Number(process.env.PORT ?? 8787), '127.0.0.1', function () {
  console.log('RingBar ' + (hub ? 'phone hub' : 'samples') + ' on http://127.0.0.1:' + this.address().port);
});
