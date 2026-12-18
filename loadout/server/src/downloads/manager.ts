import { type Download, type DownloadRequest, DownloadStatus } from '@loadout/shared';
import { createHash, randomUUID } from 'node:crypto';
import { once } from 'node:events';
import fs from 'node:fs';
import path from 'node:path';
import { badRequest, HttpError } from '../errors.ts';
import type { EventBus } from '../events.ts';
import { assertRepoId, type Fetch, type HfClient, resolveUrl } from '../hf/client.ts';
import { isGgufFile } from '../library/names.ts';
import { isInside } from '../library/roots.ts';
import { REPO_MARKER } from '../library/scan.ts';

const MAX_ACTIVE = 2;
const MAX_PATHS = 64;
const PROGRESS_INTERVAL_MS = 500;
const PART_SUFFIX = '.part';

interface Item extends Download {
	sha256: string | null;
}

export interface DownloadDeps {
	dataDir: string;
	// downloads go to the first model folder
	getDestRoot: () => string;
	hf: HfClient;
	bus: EventBus;
	onLibraryChange: () => void;
	fetchImpl?: Fetch;
}

function toPublic(item: Item): Download {
	const { sha256: _sha256, ...download } = item;
	return download;
}

async function sha256Of(file: string, signal: AbortSignal): Promise<string> {
	const hash = createHash('sha256');
	for await (const chunk of fs.createReadStream(file, { signal })) hash.update(chunk as Buffer);
	return hash.digest('hex');
}

export class DownloadManager {
	private readonly deps: DownloadDeps;
	private readonly file: string;
	private readonly items = new Map<string, Item>();
	private readonly running = new Map<string, AbortController>();

	constructor(deps: DownloadDeps) {
		this.deps = deps;
		this.file = path.join(deps.dataDir, 'downloads.json');
		if (fs.existsSync(this.file)) {
			for (const item of JSON.parse(fs.readFileSync(this.file, 'utf8')) as Item[]) {
				// work that a restart cut off goes back in the queue
				if (
					item.status === DownloadStatus.DOWNLOADING ||
					item.status === DownloadStatus.VERIFYING
				) {
					item.status = DownloadStatus.QUEUED;
				}
				item.bytesPerSecond = 0;
				this.items.set(item.id, item);
			}
		}
	}

	start(): void {
		this.pump();
	}

	list(): Download[] {
		return [...this.items.values()].map(toPublic);
	}

	async add(body: unknown): Promise<Download[]> {
		const { repo, paths } = (body ?? {}) as Partial<DownloadRequest>;
		assertRepoId(repo);
		if (!Array.isArray(paths) || paths.length === 0 || paths.length > MAX_PATHS) {
			throw badRequest(`paths must hold 1 to ${MAX_PATHS} files`);
		}
		// sizes, hashes and the set of allowed paths come from Hugging Face, not from the request
		const tree = new Map((await this.deps.hf.tree(repo)).map((entry) => [entry.path, entry]));
		const destDir = path.join(this.deps.getDestRoot(), ...repo.split('/'));

		const added: Item[] = [];
		for (const filePath of new Set(paths)) {
			const entry = typeof filePath === 'string' ? tree.get(filePath) : undefined;
			if (!entry || !isGgufFile(entry.path)) {
				throw badRequest(`not a GGUF file of ${repo}: ${String(filePath)}`);
			}
			const dest = path.join(destDir, ...entry.path.split('/'));
			if (!isInside(destDir, dest)) throw badRequest(`unsafe file path: ${entry.path}`);
			const existing = [...this.items.values()].find((item) => item.dest === dest);
			if (existing && existing.status !== DownloadStatus.ERROR) continue;
			if (existing) this.items.delete(existing.id);
			added.push({
				id: randomUUID(),
				repo,
				path: entry.path,
				dest,
				totalBytes: entry.lfs?.size ?? entry.size ?? 0,
				receivedBytes: 0,
				bytesPerSecond: 0,
				status: DownloadStatus.QUEUED,
				error: null,
				sha256: entry.lfs?.oid ?? null
			});
		}

		for (const item of added) {
			this.items.set(item.id, item);
			this.deps.bus.emit({ type: 'download', download: toPublic(item) });
		}
		this.save();
		this.pump();
		return added.map(toPublic);
	}

	pause(id: string): Download {
		const item = this.find(id);
		if (item.status === DownloadStatus.QUEUED || item.status === DownloadStatus.DOWNLOADING) {
			this.setStatus(item, DownloadStatus.PAUSED);
			this.running.get(id)?.abort();
		}
		return toPublic(item);
	}

	resume(id: string): Download {
		const item = this.find(id);
		if (item.status === DownloadStatus.PAUSED || item.status === DownloadStatus.ERROR) {
			item.error = null;
			this.setStatus(item, DownloadStatus.QUEUED);
			this.pump();
		}
		return toPublic(item);
	}

	// Cancels an unfinished download and drops its partial file, or clears a finished one from the list.
	async remove(id: string): Promise<void> {
		const item = this.find(id);
		this.items.delete(id);
		this.running.get(id)?.abort();
		if (item.status !== DownloadStatus.DONE) {
			await fs.promises.rm(item.dest + PART_SUFFIX, { force: true });
		}
		this.save();
		this.deps.bus.emit({ type: 'download_removed', id });
		this.pump();
	}

	private find(id: string): Item {
		const item = this.items.get(id);
		if (!item) throw new HttpError(404, 'no such download');
		return item;
	}

	private setStatus(item: Item, status: DownloadStatus): void {
		item.status = status;
		if (status !== DownloadStatus.DOWNLOADING) item.bytesPerSecond = 0;
		this.save();
		this.deps.bus.emit({ type: 'download', download: toPublic(item) });
	}

	private save(): void {
		fs.mkdirSync(path.dirname(this.file), { recursive: true });
		const tmp = `${this.file}.tmp`;
		fs.writeFileSync(tmp, JSON.stringify([...this.items.values()], null, '\t'));
		fs.renameSync(tmp, this.file);
	}

	private pump(): void {
		for (const item of this.items.values()) {
			if (this.running.size >= MAX_ACTIVE) return;
			if (item.status !== DownloadStatus.QUEUED || this.running.has(item.id)) continue;
			const controller = new AbortController();
			this.running.set(item.id, controller);
			void this.run(item, controller.signal)
				.catch((error: Error) => {
					// pause and remove abort the transfer on purpose
					if (controller.signal.aborted) return;
					item.error = error.message;
					this.setStatus(item, DownloadStatus.ERROR);
				})
				.finally(() => {
					this.running.delete(item.id);
					this.pump();
				});
		}
	}

	private async run(item: Item, signal: AbortSignal): Promise<void> {
		const part = item.dest + PART_SUFFIX;
		await fs.promises.mkdir(path.dirname(item.dest), { recursive: true });
		const repoDir = path.join(this.deps.getDestRoot(), ...item.repo.split('/'));
		if (isInside(this.deps.getDestRoot(), repoDir) && fs.existsSync(repoDir)) {
			await fs.promises.writeFile(path.join(repoDir, REPO_MARKER), `${item.repo}\n`);
		}

		let have = 0;
		try {
			have = (await fs.promises.stat(part)).size;
		} catch {
			// no partial file yet
		}
		if (have > item.totalBytes) {
			await fs.promises.rm(part);
			have = 0;
		}
		item.receivedBytes = have;
		this.setStatus(item, DownloadStatus.DOWNLOADING);

		if (have < item.totalBytes || item.totalBytes === 0) {
			const disk = await fs.promises.statfs(path.dirname(item.dest));
			if (disk.bavail * disk.bsize < item.totalBytes - have) {
				throw new Error('not enough free disk space');
			}
			await this.transfer(item, part, have, signal);
		}

		if (item.totalBytes > 0 && item.receivedBytes !== item.totalBytes) {
			throw new Error(`size mismatch: got ${item.receivedBytes} of ${item.totalBytes} bytes`);
		}
		if (item.sha256 !== null) {
			this.setStatus(item, DownloadStatus.VERIFYING);
			const actual = await sha256Of(part, signal);
			if (actual !== item.sha256) {
				await fs.promises.rm(part, { force: true });
				item.receivedBytes = 0;
				throw new Error('checksum mismatch: the partial file was removed, try again');
			}
		}
		await fs.promises.rename(part, item.dest);
		this.setStatus(item, DownloadStatus.DONE);
		this.deps.onLibraryChange();
		this.deps.bus.emit({ type: 'library_changed' });
	}

	private async transfer(
		item: Item,
		part: string,
		have: number,
		signal: AbortSignal
	): Promise<void> {
		const fetchImpl = this.deps.fetchImpl ?? fetch;
		const response = await fetchImpl(resolveUrl(item.repo, item.path), {
			headers: { ...this.deps.hf.headers(), ...(have > 0 ? { range: `bytes=${have}-` } : {}) },
			signal
		});
		if (response.status === 401 || response.status === 403) {
			throw new Error(
				'Hugging Face refused access: accept the repo terms and add a token in Settings'
			);
		}
		if (!response.ok || response.body === null) {
			throw new Error(`Hugging Face answered ${response.status}`);
		}
		// 200 means the server ignored the range and sends the whole file again
		const append = response.status === 206;
		if (!append) item.receivedBytes = 0;

		const out = fs.createWriteStream(part, { flags: append ? 'a' : 'w' });
		let lastEmit = Date.now();
		let lastBytes = item.receivedBytes;
		try {
			for await (const chunk of response.body) {
				if (!out.write(chunk)) await once(out, 'drain', { signal });
				item.receivedBytes += chunk.byteLength;
				const now = Date.now();
				if (now - lastEmit >= PROGRESS_INTERVAL_MS) {
					item.bytesPerSecond = Math.round(
						((item.receivedBytes - lastBytes) * 1000) / (now - lastEmit)
					);
					lastEmit = now;
					lastBytes = item.receivedBytes;
					this.deps.bus.emit({ type: 'download', download: toPublic(item) });
				}
			}
		} finally {
			out.end();
			await once(out, 'close');
		}
	}
}
