import type {
	EngineAsset,
	EngineId,
	HardwareInfo,
	LocalModel,
	ModelFile,
	ParamSpec,
	ParamValues
} from '@loadout/shared';
import type { TuneStage } from '../optimize/search.ts';

export interface ReleaseFile {
	name: string;
	url: string;
	sizeBytes: number;
	sha256: string | null;
}

export interface AdapterAsset extends EngineAsset {
	// archives to unpack into the install folder, in order
	files: ReleaseFile[];
}

export interface AdapterRelease {
	version: string;
	publishedAt: string | null;
	assets: AdapterAsset[];
}

export interface LaunchInput {
	model: LocalModel;
	sidecars: ModelFile[];
	params: ParamValues;
	port: number;
}

export interface EngineAdapter {
	id: EngineId;
	name: string;
	// file name of the server program
	serverExe: string;
	params: ParamSpec[];
	// folders outside this app where a build may be
	externalDirs(env: NodeJS.ProcessEnv): string[];
	releases(hardware: HardwareInfo): Promise<AdapterRelease[]>;
	versionOf(serverPath: string): Promise<string>;
	variantOf(dir: string): string | null;
	buildArgs(input: LaunchInput): string[];
	healthUrl(port: number): string;
	// the OpenAI-compatible chat completions endpoint
	chatUrl(port: number): string;
	nativeBench?: NativeBench;
	// settings worth trying for this model on this machine, in the order to try them
	tuneStages?(input: TuneInput): TuneStage[];
	// the program and arguments that run this engine's command line; default: serverExe in the install folder
	command?(installDir: string, args: string[]): { exe: string; args: string[] };
	// environment that keeps an install made by this app out of the user's profile
	env?(stateDir: string): Record<string, string>;
	// set when the start command returns and leaves the server running by itself
	detached?: DetachedServer;
	// why this engine cannot run on this machine, or null
	unavailable?(hardware: HardwareInfo): string | null;
	// why this engine cannot run the model, or null. exec runs the engine's command line.
	supports?(model: LocalModel, exec: EngineExec): Promise<string | null>;
	// how to get the engine when it cannot be installed from here
	installHint?: string;
	// extra environment for the server and for the commands that talk to it
	launchEnv?(port: number): Record<string, string>;
	// runs once the server answers, before it counts as running: e.g. loads the model
	prepare?(input: LaunchInput, exec: EngineExec): Promise<void>;
}

export type EngineExec = (
	args: string[],
	timeoutMs?: number
) => Promise<{ code: number; stdout: string; stderr: string }>;

export interface DetachedServer {
	// arguments that stop the server
	stopArgs: string[];
	// reads what the start command printed: the reason it did not start a server, or null
	problem(stdout: string): string | null;
}

export interface TuneInput {
	model: LocalModel;
	hardware: HardwareInfo;
	// the starting point of the search
	params: ParamValues;
}

export interface BenchSizes {
	promptTokens: number;
	genTokens: number;
	repetitions: number;
}

// An engine's own benchmark program, which loads the model without a server.
export interface NativeBench {
	exe: string;
	buildArgs(input: LaunchInput, sizes: BenchSizes): string[];
	parse(stdout: string): { promptTps: number; genTps: number };
}
