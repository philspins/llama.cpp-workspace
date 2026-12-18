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
}

export interface TuneInput {
	model: LocalModel;
	hardware: HardwareInfo;
	// the starting point of the search
	params: ParamValues;
	// the files loaded with the model
	sidecars?: ModelFile[];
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
