// Runs the API server (restarting on change) and the vite dev server together.
import { spawn } from 'node:child_process';

const npm = process.platform === 'win32' ? 'npm.cmd' : 'npm';
const children = ['server', 'web'].map((workspace) =>
	spawn(npm, ['run', 'dev', '-w', workspace], { stdio: 'inherit', shell: true })
);

const stop = () => children.forEach((child) => child.kill());
process.on('SIGINT', stop);
children.forEach((child) => child.on('exit', stop));
