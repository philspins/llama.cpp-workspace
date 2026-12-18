import fastifyStatic from '@fastify/static';
import { type HardwareInfo, HfSort } from '@loadout/shared';
import Fastify, { type FastifyInstance } from 'fastify';
import fs from 'node:fs';
import path from 'node:path';
import { BenchService } from './bench/service.ts';
import { BenchStore } from './bench/store.ts';
import { type Config, WEB_DIST } from './config.ts';
import { DownloadManager } from './downloads/manager.ts';
import { llamaCppAdapter } from './engines/llamacpp.ts';
import { magnitudeAdapter } from './engines/magnitude.ts';
import { strataAdapter } from './engines/strata.ts';
import type { EngineAdapter } from './engines/adapter.ts';
import { EngineService } from './engines/service.ts';
import { EventBus } from './events.ts';
import { assertRepoId, HfClient } from './hf/client.ts';
import { toRepo, toSummary } from './hf/repo.ts';
import { badRequest, HttpError } from './errors.ts';
import { detectHardware } from './hardware/detect.ts';
import { JobTracker } from './jobs.ts';
import { LibraryService } from './library/library.ts';
import { OptimizeService } from './optimize/service.ts';
import { ProfileService } from './profiles/service.ts';
import { ProfileStore } from './profiles/store.ts';
import { Runner } from './runner/runner.ts';
import { isAllowedOrigin, isLocalHost } from './security.ts';
import { SettingsStore } from './settings.ts';

const HF_SORTS = new Set<string>(Object.values(HfSort));

export interface AppDeps {
	config: Config;
	settings: SettingsStore;
	detect?: (modelDirs: string[]) => Promise<HardwareInfo>;
	library?: LibraryService;
	hf?: HfClient;
	adapters?: EngineAdapter[];
}

export async function buildApp(deps: AppDeps): Promise<FastifyInstance> {
	const { config, settings } = deps;
	const detect = deps.detect ?? detectHardware;
	let hardware: Promise<HardwareInfo> | null = null;
	const library = deps.library ?? new LibraryService(() => settings.modelDirs);
	const hf = deps.hf ?? new HfClient(() => settings.hfToken);
	const bus = new EventBus();
	const downloads = new DownloadManager({
		dataDir: config.dataDir,
		getDestRoot: () => settings.modelDirs[0],
		hf,
		bus,
		onLibraryChange: () => {
			library.invalidate();
			hardware = null;
		}
	});
	const app = Fastify({ logger: false });

	const jobs = new JobTracker(bus);
	const engines: EngineService = new EngineService({
		dataDir: config.dataDir,
		adapters: deps.adapters ?? [llamaCppAdapter, strataAdapter, magnitudeAdapter],
		getExtraDirs: () => settings.engineDirs,
		getHardware: () => getHardware(false),
		jobs,
		bus,
		isInUse: (installId) => runner.activeInstallId === installId
	});
	const runner = new Runner({ engines, library, bus, getPort: () => settings.enginePort });
	const benchStore = new BenchStore(path.join(config.dataDir, 'loadout.db'));
	const bench = new BenchService({
		runner,
		store: benchStore,
		jobs,
		bus,
		getHardware: () => getHardware(false)
	});
	const profileStore = new ProfileStore(path.join(config.dataDir, 'loadout.db'));
	const profiles = new ProfileService({ store: profileStore, engines, bus });
	const optimize = new OptimizeService({
		runner,
		bench,
		profiles,
		jobs,
		getHardware: (refresh = false) => getHardware(refresh)
	});
	app.addHook('onClose', async () => {
		await runner.stop();
		benchStore.close();
		profileStore.close();
	});

	app.addHook('onRequest', async (request, reply) => {
		const { host, origin } = request.headers;
		if (!isLocalHost(host) || !isAllowedOrigin(origin, host)) {
			return reply.code(403).send({ error: 'request is not from this machine' });
		}
	});

	app.setErrorHandler((error: Error & { statusCode?: number }, _request, reply) => {
		const known = error instanceof HttpError || (error.statusCode ?? 500) < 500;
		if (!known) console.error(error);
		return reply
			.code(error.statusCode ?? 500)
			.send({ error: known ? error.message : 'internal error' });
	});

	const getHardware = (refresh: boolean) => {
		if (refresh || hardware === null) {
			const pending = detect(settings.modelDirs);
			hardware = pending;
			// do not keep a failed probe
			pending.catch(() => {
				if (hardware === pending) hardware = null;
			});
		}
		return hardware;
	};

	app.get('/api/health', async () => ({ ok: true }));

	app.get('/api/hardware', async (request) => {
		const { refresh } = request.query as { refresh?: string };
		return getHardware(refresh === '1');
	});

	app.get('/api/settings', async () => settings.toPublic());

	app.put('/api/settings', async (request) => {
		const next = settings.update(request.body);
		hardware = null;
		library.invalidate();
		return next;
	});

	app.get('/api/library', async (request) => {
		const { rescan } = request.query as { rescan?: string };
		return library.get(rescan === '1');
	});

	app.post('/api/library/delete', async (request) => {
		const wanted = (request.body as { paths?: unknown } | null)?.paths;
		if (Array.isArray(wanted) && runner.activePaths.some((file) => wanted.includes(file))) {
			throw new HttpError(409, 'the running model uses these files: stop it first');
		}
		const result = await library.delete(request.body);
		// free disk space changed
		hardware = null;
		return result;
	});

	app.get('/api/hf/search', async (request) => {
		const {
			q = '',
			sort = HfSort.TRENDING,
			limit = '40'
		} = request.query as Record<string, string>;
		if (q.length > 200) throw badRequest('search text is too long');
		if (!HF_SORTS.has(sort)) throw badRequest('unknown sort order');
		const count = Math.min(Math.max(Number.parseInt(limit, 10) || 40, 1), 100);
		return (await hf.search(q.trim(), sort, count)).map(toSummary);
	});

	app.get('/api/hf/repo', async (request) => {
		const { id } = request.query as { id?: string };
		assertRepoId(id);
		const [raw, tree, current] = await Promise.all([hf.details(id), hf.tree(id), library.get()]);
		return toRepo(raw, tree, current);
	});

	app.get('/api/downloads', async () => downloads.list());
	app.post('/api/downloads', async (request) => downloads.add(request.body));
	app.post('/api/downloads/:id/pause', async (request) =>
		downloads.pause((request.params as { id: string }).id)
	);
	app.post('/api/downloads/:id/resume', async (request) =>
		downloads.resume((request.params as { id: string }).id)
	);
	app.delete('/api/downloads/:id', async (request) => {
		await downloads.remove((request.params as { id: string }).id);
		return { ok: true };
	});

	app.get('/api/events', (request, reply) => {
		reply.hijack();
		reply.raw.writeHead(200, {
			'content-type': 'text/event-stream',
			'cache-control': 'no-cache',
			connection: 'keep-alive'
		});
		reply.raw.write(': connected\n\n');
		const unsubscribe = bus.subscribe((event) => {
			reply.raw.write(`data: ${JSON.stringify(event)}\n\n`);
		});
		// proxies drop a silent connection
		const heartbeat = setInterval(() => reply.raw.write(': ping\n\n'), 20000);
		request.raw.on('close', () => {
			clearInterval(heartbeat);
			unsubscribe();
		});
	});

	const idParam = (request: { params: unknown }) => (request.params as { id: string }).id;

	app.get('/api/engines', async () => engines.list());
	app.get('/api/engines/support', async (request) => {
		const { modelId } = request.query as { modelId?: string };
		const model = (await library.get()).models.find((item) => item.id === modelId);
		if (!model) throw new HttpError(404, 'that model is no longer in the library');
		return engines.support(model);
	});
	app.get('/api/engines/:id/releases', async (request) => engines.releases(idParam(request)));
	app.post('/api/engines/:id/install', async (request) =>
		engines.install(idParam(request), request.body)
	);
	app.delete('/api/engines/installs/:id', async (request) => {
		await engines.uninstall(idParam(request));
		return { ok: true };
	});

	app.get('/api/jobs', async () => jobs.list());
	app.delete('/api/jobs/:id', async (request) => {
		jobs.dismiss(idParam(request));
		return { ok: true };
	});

	app.post('/api/jobs/:id/cancel', async (request) => {
		jobs.cancel(idParam(request));
		return { ok: true };
	});

	app.get('/api/bench', async () => bench.list());
	app.post('/api/bench', async (request) => bench.start(request.body));
	app.delete('/api/bench/:id', async (request) => {
		bench.remove(Number(idParam(request)));
		return { ok: true };
	});

	app.get('/api/profiles', async () => profiles.list());
	app.post('/api/profiles', async (request) => profiles.saveFromRequest(request.body));
	app.delete('/api/profiles/:id', async (request) => {
		profiles.remove(Number(idParam(request)));
		return { ok: true };
	});

	app.post('/api/optimize', async (request) => optimize.start(request.body));

	app.get('/api/run', async () => runner.snapshot());
	app.post('/api/run', async (request) => runner.start(request.body));
	app.post('/api/run/stop', async () => runner.stop());

	downloads.start();

	if (fs.existsSync(WEB_DIST)) {
		await app.register(fastifyStatic, { root: WEB_DIST });
	} else {
		app.get('/', async (_request, reply) =>
			reply.type('text/plain').send('The web app is not built yet. Run: npm run build')
		);
	}

	return app;
}
