import type {
	ApiError,
	BenchRequest,
	BenchResult,
	DeleteResult,
	Download,
	EngineInfo,
	EngineRelease,
	EngineSupport,
	HardwareInfo,
	HfModelSummary,
	HfRepo,
	HfSort,
	Job,
	LaunchRequest,
	Library,
	OptimizeRequest,
	Profile,
	ProfileRequest,
	RunSnapshot,
	RunState,
	Settings,
	SettingsUpdate
} from '@loadout/shared';

async function request<T>(path: string, init?: RequestInit): Promise<T> {
	const response = await fetch(`/api${path}`, init);
	if (!response.ok) {
		let message = `${response.status} ${response.statusText}`;
		try {
			message = ((await response.json()) as ApiError).error ?? message;
		} catch {
			// not JSON: keep the status text
		}
		throw new Error(message);
	}
	return (await response.json()) as T;
}

const json = (method: string, body: unknown): RequestInit => ({
	method,
	headers: { 'content-type': 'application/json' },
	body: JSON.stringify(body)
});

export const api = {
	hardware: (refresh = false) => request<HardwareInfo>(`/hardware${refresh ? '?refresh=1' : ''}`),
	library: (rescan = false) => request<Library>(`/library${rescan ? '?rescan=1' : ''}`),
	deleteFiles: (paths: string[]) =>
		request<DeleteResult>('/library/delete', json('POST', { paths })),
	hfSearch: (query: string, sort: HfSort) =>
		request<HfModelSummary[]>(`/hf/search?${new URLSearchParams({ q: query, sort })}`),
	hfRepo: (id: string) => request<HfRepo>(`/hf/repo?${new URLSearchParams({ id })}`),
	downloads: () => request<Download[]>('/downloads'),
	startDownload: (repo: string, paths: string[]) =>
		request<Download[]>('/downloads', json('POST', { repo, paths })),
	pauseDownload: (id: string) => request<Download>(`/downloads/${id}/pause`, { method: 'POST' }),
	resumeDownload: (id: string) => request<Download>(`/downloads/${id}/resume`, { method: 'POST' }),
	removeDownload: (id: string) => request<{ ok: true }>(`/downloads/${id}`, { method: 'DELETE' }),
	engines: () => request<EngineInfo[]>('/engines'),
	engineSupport: (modelId: string) =>
		request<EngineSupport>(`/engines/support?${new URLSearchParams({ modelId })}`),
	engineReleases: (engine: string) =>
		request<EngineRelease[]>(`/engines/${encodeURIComponent(engine)}/releases`),
	installEngine: (engine: string, version: string, variant: string) =>
		request<Job>(
			`/engines/${encodeURIComponent(engine)}/install`,
			json('POST', { version, variant })
		),
	uninstallEngine: (installId: string) =>
		request<{ ok: true }>(`/engines/installs/${installId}`, { method: 'DELETE' }),
	jobs: () => request<Job[]>('/jobs'),
	dismissJob: (id: string) => request<{ ok: true }>(`/jobs/${id}`, { method: 'DELETE' }),
	cancelJob: (id: string) => request<{ ok: true }>(`/jobs/${id}/cancel`, { method: 'POST' }),
	benchResults: () => request<BenchResult[]>('/bench'),
	startBench: (bench: BenchRequest) => request<Job>('/bench', json('POST', bench)),
	removeBench: (id: number) => request<{ ok: true }>(`/bench/${id}`, { method: 'DELETE' }),
	profiles: () => request<Profile[]>('/profiles'),
	saveProfile: (profile: ProfileRequest) => request<Profile>('/profiles', json('POST', profile)),
	removeProfile: (id: number) => request<{ ok: true }>(`/profiles/${id}`, { method: 'DELETE' }),
	startOptimize: (optimize: OptimizeRequest) => request<Job>('/optimize', json('POST', optimize)),
	run: () => request<RunSnapshot>('/run'),
	startRun: (launch: LaunchRequest) => request<RunState>('/run', json('POST', launch)),
	stopRun: () => request<RunState>('/run/stop', { method: 'POST' }),
	settings: () => request<Settings>('/settings'),
	updateSettings: (update: SettingsUpdate) => request<Settings>('/settings', json('PUT', update))
};
