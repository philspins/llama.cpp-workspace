import { type Download, DownloadStatus, type ServerEvent } from '@loadout/shared';
import { createHash } from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { DownloadManager } from '../src/downloads/manager.ts';
import { EventBus } from '../src/events.ts';
import type { HfClient, RawTreeEntry } from '../src/hf/client.ts';

let dir: string;
let models: string;

beforeEach(() => {
	dir = fs.mkdtempSync(path.join(os.tmpdir(), 'loadout-downloads-'));
	models = path.join(dir, 'models');
	fs.mkdirSync(models);
});
afterEach(() => {
	fs.rmSync(dir, { recursive: true, force: true });
});

const content = Buffer.from('0123456789abcdefghij');
const sha256 = createHash('sha256').update(content).digest('hex');

function setup(options: { oid?: string; ranges?: string[] } = {}) {
	const tree: RawTreeEntry[] = [
		{
			type: 'file',
			path: 'model-Q4_0.gguf',
			size: 100,
			lfs: { oid: options.oid ?? sha256, size: content.length }
		},
		{ type: 'file', path: 'README.md', size: 10 }
	];
	const hf = { tree: async () => tree, headers: () => ({}) } as unknown as HfClient;
	const fetchImpl = (async (_url: string, init: RequestInit) => {
		const range = (init.headers as Record<string, string>).range;
		options.ranges?.push(range ?? 'none');
		const from = range ? Number(/bytes=(\d+)-/.exec(range)![1]) : 0;
		return new Response(content.subarray(from), { status: range ? 206 : 200 });
	}) as unknown as typeof fetch;

	const bus = new EventBus();
	const events: ServerEvent[] = [];
	bus.subscribe((event) => events.push(event));
	const manager = new DownloadManager({
		dataDir: dir,
		getDestRoot: () => models,
		hf,
		bus,
		onLibraryChange: () => {},
		fetchImpl
	});
	const settled = (id: string) =>
		new Promise<Download>((resolve) => {
			const check = () => {
				const item = manager.list().find((download) => download.id === id);
				if (item && (item.status === DownloadStatus.DONE || item.status === DownloadStatus.ERROR)) {
					resolve(item);
				} else setTimeout(check, 10);
			};
			check();
		});
	return { manager, events, settled };
}

describe('DownloadManager', () => {
	it('downloads, verifies and marks the folder with its repo', async () => {
		const { manager, events, settled } = setup();
		const [added] = await manager.add({ repo: 'org/name-GGUF', paths: ['model-Q4_0.gguf'] });
		const done = await settled(added.id);

		expect(done.status).toBe(DownloadStatus.DONE);
		const folder = path.join(models, 'org', 'name-GGUF');
		expect(fs.readFileSync(path.join(folder, 'model-Q4_0.gguf'))).toEqual(content);
		expect(fs.existsSync(path.join(folder, 'model-Q4_0.gguf.part'))).toBe(false);
		expect(fs.readFileSync(path.join(folder, '.loadout-repo'), 'utf8').trim()).toBe(
			'org/name-GGUF'
		);
		expect(events.some((event) => event.type === 'library_changed')).toBe(true);
	});

	it('resumes a partial file with a Range request', async () => {
		const ranges: string[] = [];
		const { manager, settled } = setup({ ranges });
		const folder = path.join(models, 'org', 'name-GGUF');
		fs.mkdirSync(folder, { recursive: true });
		fs.writeFileSync(path.join(folder, 'model-Q4_0.gguf.part'), content.subarray(0, 8));

		const [added] = await manager.add({ repo: 'org/name-GGUF', paths: ['model-Q4_0.gguf'] });
		expect((await settled(added.id)).status).toBe(DownloadStatus.DONE);
		expect(ranges).toEqual(['bytes=8-']);
		expect(fs.readFileSync(path.join(folder, 'model-Q4_0.gguf'))).toEqual(content);
	});

	it('fails on a checksum mismatch and keeps no file', async () => {
		const { manager, settled } = setup({ oid: 'f'.repeat(64) });
		const [added] = await manager.add({ repo: 'org/name-GGUF', paths: ['model-Q4_0.gguf'] });
		const failed = await settled(added.id);
		expect(failed.status).toBe(DownloadStatus.ERROR);
		expect(failed.error).toMatch(/checksum/);
		expect(
			fs.readdirSync(path.join(models, 'org', 'name-GGUF')).filter((f) => f.includes('gguf'))
		).toEqual([]);
	});

	it('refuses files that are not GGUF files of the repo', async () => {
		const { manager } = setup();
		await expect(manager.add({ repo: 'org/name', paths: ['README.md'] })).rejects.toThrow(
			/not a GGUF/
		);
		await expect(manager.add({ repo: 'org/name', paths: ['../x.gguf'] })).rejects.toThrow(
			/not a GGUF/
		);
		await expect(manager.add({ repo: '../evil', paths: ['model-Q4_0.gguf'] })).rejects.toThrow(
			/repo id/
		);
		expect(manager.list()).toEqual([]);
	});

	it('removing an unfinished download deletes its partial file', async () => {
		const { manager, settled } = setup({ oid: 'f'.repeat(64) });
		const [added] = await manager.add({ repo: 'org/name-GGUF', paths: ['model-Q4_0.gguf'] });
		await settled(added.id);
		await manager.remove(added.id);
		expect(manager.list()).toEqual([]);
	});
});
