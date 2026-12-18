import { EngineId, GpuVendor, type HardwareInfo, type ParamSpec, ParamType } from '@loadout/shared';
import path from 'node:path';
import { execute } from '../exec.ts';
import type { AdapterRelease, EngineAdapter, LaunchInput } from './adapter.ts';

const RELEASES_URL = 'https://api.github.com/repos/Niko1221/Strata/releases?per_page=10';
// the control program; it fetches the engine build for the graphics card itself, from the same repo
const CONTROL_ASSET = /^strata-control-[\d.]+-windows-x86_64\.zip$/;
const VARIANT = 'windows-x86_64';
const PLAN_TIMEOUT_MS = 2 * 60 * 1000;

interface GithubRelease {
	tag_name: string;
	published_at?: string;
	assets: { name: string; size: number; browser_download_url: string; digest?: string | null }[];
}

const PARAMS: ParamSpec[] = [
	{
		key: 'ctx',
		label: 'Context size',
		help: 'Tokens of prompt and answer the model can hold. Empty uses the largest size that fits.',
		type: ParamType.INT,
		min: 1024,
		max: 1048576,
		default: 32768
	},
	{
		key: 'kv',
		label: 'Context memory format',
		help: 'A smaller format saves memory per token of context.',
		type: ParamType.ENUM,
		options: ['int8', 'q4_0', 'k8v4', 'k8v8', 'fp8', 'fp16'],
		default: null
	},
	{
		key: 'drafting',
		label: 'Drafting',
		help: 'A small draft model that speeds up generation.',
		type: ParamType.ENUM,
		options: ['auto', 'mtp', 'dflash2', 'dfly', 'off'],
		default: null
	},
	{
		key: 'parallel',
		label: 'Parallel requests',
		help: 'Empty fits the number to the graphics card.',
		type: ParamType.INT,
		min: 1,
		max: 64,
		default: null
	}
];

const FLAGS: Record<string, string> = {
	ctx: '--context',
	kv: '--kv',
	drafting: '--drafting',
	parallel: '--parallel'
};

export function parseStrataReleases(raw: GithubRelease[]): AdapterRelease[] {
	const releases: AdapterRelease[] = [];
	for (const release of raw) {
		const asset = release.assets.find((item) => CONTROL_ASSET.test(item.name));
		if (!asset) continue;
		releases.push({
			version: release.tag_name,
			publishedAt: release.published_at ?? null,
			assets: [
				{
					variant: VARIANT,
					sizeBytes: asset.size,
					recommended: true,
					files: [
						{
							name: asset.name,
							url: asset.browser_download_url,
							sizeBytes: asset.size,
							sha256: asset.digest?.startsWith('sha256:') ? asset.digest.slice(7) : null
						}
					]
				}
			]
		});
	}
	return releases;
}

interface StrataReply {
	ok?: boolean;
	serving?: boolean;
	message?: string;
	error?: { message?: string };
}

// Strata prints one JSON document per command with --output json. Returns why it did not do the job, or null.
export function strataProblem(stdout: string): string | null {
	const line = stdout
		.split(/\r?\n/)
		.reverse()
		.find((item) => item.trim().startsWith('{'));
	if (!line) return 'Strata printed no answer';
	let reply: StrataReply;
	try {
		reply = JSON.parse(line) as StrataReply;
	} catch {
		return 'Strata printed an answer that could not be read';
	}
	if (reply.ok === false) return reply.error?.message ?? 'Strata reported an error';
	if (reply.serving === false) return reply.message ?? 'Strata did not start a server';
	return null;
}

// The archive carries its own Python; strata.cmd does the same without a shell in between.
function command(installDir: string, args: string[]) {
	return {
		exe: path.join(installDir, 'python', 'python.exe'),
		args: [path.join(installDir, 'strata.py'), ...args]
	};
}

const JSON_MODE = ['--no-tui', '--yes', '--output', 'json'];

export const strataAdapter: EngineAdapter = {
	id: EngineId.STRATA,
	name: 'Strata',
	// the file that marks an install folder
	serverExe: 'strata.py',
	params: PARAMS,

	externalDirs: () => [],

	async releases() {
		const response = await fetch(RELEASES_URL, {
			headers: { 'user-agent': 'loadout', accept: 'application/vnd.github+json' }
		});
		if (!response.ok) throw new Error(`GitHub answered ${response.status}`);
		return parseStrataReleases((await response.json()) as GithubRelease[]);
	},

	async versionOf(serverPath) {
		// prints "strata 0.2.34 (build 0.1.84; python ...)"
		const { exe, args } = command(path.dirname(serverPath), ['--version']);
		const { stdout } = await execute(exe, args);
		return /strata (\S+)/.exec(stdout)?.[1] ?? 'unknown';
	},

	variantOf: () => null,
	command,

	// Strata keeps settings, state and engine builds under the user profile unless told otherwise.
	env: (stateDir) => ({
		APPDATA: path.join(stateDir, 'Roaming'),
		LOCALAPPDATA: path.join(stateDir, 'Local'),
		STRATA_COMPONENTS_DIR: path.join(stateDir, 'components'),
		STRATA_UPDATE_CHECK: '0',
		STRATA_NO_HANDOVER: '1',
		PYTHONUTF8: '1',
		PYTHONNOUSERSITE: '1',
		PYTHONHOME: '',
		PYTHONPATH: ''
	}),

	// "launch" starts the server in the background, prints its address and returns
	buildArgs({ model, params, port }: LaunchInput) {
		const args = [
			'launch',
			'--model-path',
			model.files[0].path,
			'--port',
			String(port),
			'--access',
			'local',
			...JSON_MODE
		];
		for (const [key, flag] of Object.entries(FLAGS)) {
			const value = params[key];
			if (value !== null && value !== undefined) args.push(flag, String(value));
		}
		return args;
	},

	detached: {
		stopArgs: ['launch', '--stop', ...JSON_MODE],
		problem: strataProblem
	},

	healthUrl: (port) => `http://127.0.0.1:${port}/health`,
	chatUrl: (port) => `http://127.0.0.1:${port}/v1/chat/completions`,

	unavailable(hardware: HardwareInfo) {
		const usable = hardware.gpus.some((gpu) => !gpu.integrated && gpu.vendor !== GpuVendor.OTHER);
		return usable
			? null
			: 'Strata needs a discrete NVIDIA, AMD or Intel Arc Pro graphics card on Windows, and has no CPU engine.';
	},

	// Strata runs only the model builds it knows. Its dry run says whether it takes these files; nothing changes.
	async supports(model, exec) {
		const { stdout } = await exec(
			['launch', '--plan', '--model-path', model.files[0].path, ...JSON_MODE],
			PLAN_TIMEOUT_MS
		);
		return strataProblem(stdout);
	}
};
