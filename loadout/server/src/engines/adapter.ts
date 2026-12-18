import type {
	EngineAsset,
	EngineId,
	HardwareInfo,
	LocalModel,
	ModelFile,
	ParamSpec,
	ParamValues
} from '@loadout/shared';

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
}
