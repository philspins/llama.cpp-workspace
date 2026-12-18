export * from './estimate.ts';

export const APP_NAME = 'Loadout';

export const DEFAULT_MANAGER_PORT = 8642;
export const DEFAULT_ENGINE_PORT = 8080;

export const GpuVendor = {
	NVIDIA: 'nvidia',
	INTEL: 'intel',
	AMD: 'amd',
	OTHER: 'other'
} as const;
export type GpuVendor = (typeof GpuVendor)[keyof typeof GpuVendor];

export interface GpuInfo {
	name: string;
	vendor: GpuVendor;
	// dedicated VRAM; 0 for an integrated GPU
	dedicatedBytes: number;
	// system RAM that Windows can lend to the GPU
	sharedBytes: number;
	// free dedicated VRAM, when the driver reports it
	freeBytes: number | null;
	driverVersion: string | null;
	integrated: boolean;
}

export interface DiskInfo {
	path: string;
	exists: boolean;
	totalBytes: number;
	freeBytes: number;
}

export interface HardwareInfo {
	hostname: string;
	os: string;
	cpu: {
		name: string;
		physicalCores: number;
		logicalCores: number;
	};
	ram: {
		totalBytes: number;
		freeBytes: number;
	};
	gpus: GpuInfo[];
	disks: DiskInfo[];
	detectedAt: string;
}

export interface Settings {
	modelDirs: string[];
	// folders with engine builds made outside this app
	engineDirs: string[];
	enginePort: number;
	// the token itself never leaves the server
	hfTokenSet: boolean;
}

export interface SettingsUpdate {
	modelDirs?: string[];
	engineDirs?: string[];
	enginePort?: number;
	// empty string clears the token
	hfToken?: string;
}

export interface ApiError {
	error: string;
}

export const ModelFileRole = {
	WEIGHTS: 'weights',
	MMPROJ: 'mmproj',
	ENGRAM: 'engram'
} as const;
export type ModelFileRole = (typeof ModelFileRole)[keyof typeof ModelFileRole];

export const ModelSource = {
	MODELS_DIR: 'models_dir',
	HF_CACHE: 'hf_cache'
} as const;
export type ModelSource = (typeof ModelSource)[keyof typeof ModelSource];

export interface ModelFile {
	path: string;
	name: string;
	sizeBytes: number;
	role: ModelFileRole;
	// quant label of a sidecar, e.g. Q8_0
	quant: string | null;
}

export interface ModelMetadata {
	architecture: string | null;
	// e.g. "35B" or "256x23B", as written by the converter
	sizeLabel: string | null;
	contextLength: number | null;
	blockCount: number | null;
	embeddingLength: number | null;
	headCount: number | null;
	headCountKv: number | null;
	// size of one attention key and value per head, when it differs from embedding / heads
	keyLength: number | null;
	valueLength: number | null;
	// hybrid models: only every Nth layer has attention, and so a KV cache
	fullAttentionInterval: number | null;
	expertCount: number | null;
	// bytes of the per-layer embedding table inside the weight files (a lookup table read a few rows at a time)
	lookupTableBytes: number;
	hasChatTemplate: boolean;
	baseModel: string | null;
	license: string | null;
}

export interface LocalModel {
	id: string;
	// file name without quant, shard and extension parts
	name: string;
	quant: string | null;
	bitDepth: number | null;
	source: ModelSource;
	// Hugging Face repo id, known for files in the HF cache
	repo: string | null;
	dir: string;
	files: ModelFile[];
	sidecars: ModelFile[];
	// weights only, without sidecars
	sizeBytes: number;
	// false when a shard of a split model is missing
	complete: boolean;
	modifiedAt: string;
	metadata: ModelMetadata | null;
}

export interface LibraryRoot {
	path: string;
	source: ModelSource;
	exists: boolean;
}

export interface Library {
	roots: LibraryRoot[];
	models: LocalModel[];
	// sidecars that match no model
	looseFiles: ModelFile[];
	scannedAt: string;
}

export interface DeleteRequest {
	paths: string[];
}

export interface DeleteResult {
	deleted: string[];
	freedBytes: number;
}

export const HfSort = {
	TRENDING: 'trendingScore',
	DOWNLOADS: 'downloads',
	LIKES: 'likes',
	MODIFIED: 'lastModified',
	CREATED: 'createdAt'
} as const;
export type HfSort = (typeof HfSort)[keyof typeof HfSort];

export interface HfModelSummary {
	id: string;
	downloads: number;
	likes: number;
	lastModified: string | null;
	gated: boolean;
	contextLength: number | null;
	parameterCount: number | null;
	hasVision: boolean;
	// the repo's own tags, without the ones every repo has
	tags: string[];
	// quant labels found in the file names, smallest first
	quants: string[];
	// lowest and highest bit depth among them
	minBits: number | null;
	maxBits: number | null;
}

export interface HfFile {
	path: string;
	sizeBytes: number;
	sha256: string | null;
	// already in a model folder, by name and size
	local: boolean;
}

// Files that come with a model but do not run on their own.
export const AddonKind = {
	// a small set of weight edits applied on top of a model
	ADAPTER: 'adapter',
	// a small model that guesses tokens ahead for speculative decoding
	DRAFT: 'draft'
} as const;
export type AddonKind = (typeof AddonKind)[keyof typeof AddonKind];

export interface HfVariant {
	// stable within one repo
	key: string;
	name: string;
	quant: string | null;
	bitDepth: number | null;
	files: HfFile[];
	sizeBytes: number;
	local: boolean;
	// set when the files are an add-on to a model, not a model
	addon: AddonKind | null;
}

export interface HfSidecar {
	file: HfFile;
	role: ModelFileRole;
	quant: string | null;
}

export interface HfRepo extends HfModelSummary {
	license: string | null;
	baseModels: string[];
	variants: HfVariant[];
	sidecars: HfSidecar[];
}

export const DownloadStatus = {
	QUEUED: 'queued',
	DOWNLOADING: 'downloading',
	PAUSED: 'paused',
	VERIFYING: 'verifying',
	DONE: 'done',
	ERROR: 'error'
} as const;
export type DownloadStatus = (typeof DownloadStatus)[keyof typeof DownloadStatus];

export interface Download {
	id: string;
	repo: string;
	path: string;
	dest: string;
	totalBytes: number;
	receivedBytes: number;
	bytesPerSecond: number;
	status: DownloadStatus;
	error: string | null;
}

export interface DownloadRequest {
	repo: string;
	paths: string[];
}

export const EngineId = {
	LLAMA_CPP: 'llama.cpp'
} as const;
export type EngineId = (typeof EngineId)[keyof typeof EngineId];

export interface EngineInstall {
	id: string;
	engine: EngineId;
	version: string;
	// build flavor, e.g. cuda-12.4, vulkan; null when unknown
	variant: string | null;
	// folder that holds the server program
	dir: string;
	// installed by this app, so it can be removed here
	managed: boolean;
}

export interface EngineAsset {
	variant: string;
	sizeBytes: number;
	// the best match for this machine's GPU
	recommended: boolean;
}

export interface EngineRelease {
	version: string;
	publishedAt: string | null;
	assets: EngineAsset[];
}

export const ParamType = {
	INT: 'int',
	ENUM: 'enum'
} as const;
export type ParamType = (typeof ParamType)[keyof typeof ParamType];

export type ParamValue = number | string | null;
// null leaves the choice to the engine
export type ParamValues = Record<string, ParamValue>;

export interface ParamSpec {
	key: string;
	label: string;
	help: string;
	type: ParamType;
	min?: number;
	max?: number;
	options?: string[];
	default: ParamValue;
}

export interface EngineInfo {
	id: EngineId;
	name: string;
	installs: EngineInstall[];
	params: ParamSpec[];
	// has its own benchmark tool
	nativeBench: boolean;
}

export interface EngineInstallRequest {
	version: string;
	variant: string;
}

export const JobStatus = {
	RUNNING: 'running',
	DONE: 'done',
	ERROR: 'error'
} as const;
export type JobStatus = (typeof JobStatus)[keyof typeof JobStatus];

export interface Job {
	id: string;
	title: string;
	status: JobStatus;
	// 0 to 1, or null when the amount of work is not known
	progress: number | null;
	message: string;
	error: string | null;
	cancelable: boolean;
}

export interface LaunchRequest {
	installId: string;
	modelId: string;
	params: ParamValues;
	// vision projector and lookup table files to load with the model
	sidecarPaths: string[];
	// passed to the engine as written, after the generated arguments
	extraArgs: string;
}

export const RunStatus = {
	STOPPED: 'stopped',
	STARTING: 'starting',
	RUNNING: 'running',
	FAILED: 'failed'
} as const;
export type RunStatus = (typeof RunStatus)[keyof typeof RunStatus];

export interface RunState {
	status: RunStatus;
	engine: EngineId | null;
	installId: string | null;
	modelId: string | null;
	modelName: string | null;
	url: string | null;
	command: string | null;
	startedAt: string | null;
	error: string | null;
}

export interface RunSnapshot {
	state: RunState;
	log: string[];
}

export const BenchKind = {
	// through the engine's own HTTP server: works for every engine and includes time to first token
	SERVER: 'server',
	// the engine's own benchmark tool, without a server
	NATIVE: 'native'
} as const;
export type BenchKind = (typeof BenchKind)[keyof typeof BenchKind];

export interface BenchRequest extends LaunchRequest {
	kind: BenchKind;
	promptTokens: number;
	genTokens: number;
	repetitions: number;
}

export interface BenchResult {
	id: number;
	createdAt: string;
	kind: BenchKind;
	engine: EngineId;
	engineVersion: string;
	engineVariant: string | null;
	modelId: string;
	modelName: string;
	quant: string | null;
	params: ParamValues;
	extraArgs: string;
	// tokens actually measured, medians over the repetitions
	promptTokens: number;
	genTokens: number;
	repetitions: number;
	promptTps: number;
	genTps: number;
	ttftMs: number | null;
	loadMs: number | null;
	gpu: string | null;
}

export const ProfileKind = {
	USER: 'user',
	// written by the optimizer
	TUNED: 'tuned'
} as const;
export type ProfileKind = (typeof ProfileKind)[keyof typeof ProfileKind];

// A saved set of launch parameters for one model on one engine.
export interface Profile {
	id: number;
	modelId: string;
	engine: EngineId;
	name: string;
	kind: ProfileKind;
	params: ParamValues;
	sidecarPaths: string[];
	extraArgs: string;
	// how it was found, for a tuned profile
	note: string | null;
	updatedAt: string;
}

// Saving under a name that exists for the model and engine replaces that profile.
export interface ProfileRequest {
	modelId: string;
	engine: EngineId;
	name: string;
	params: ParamValues;
	sidecarPaths: string[];
	extraArgs: string;
}

export interface OptimizeRequest extends LaunchRequest {
	// the request to make fast: tokens of new prompt and tokens of answer
	promptTokens: number;
	genTokens: number;
	// also look for the largest context that keeps the speed
	findMaxContext: boolean;
}

export type ServerEvent =
	| { type: 'download'; download: Download }
	| { type: 'download_removed'; id: string }
	| { type: 'library_changed' }
	| { type: 'job'; job: Job }
	| { type: 'job_removed'; id: string }
	| { type: 'engines_changed' }
	| { type: 'run_state'; state: RunState }
	| { type: 'run_log'; lines: string[] }
	| { type: 'bench_changed' }
	| { type: 'profiles_changed' };
