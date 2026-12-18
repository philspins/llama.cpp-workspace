<script lang="ts">
	import {
		BenchKind,
		type EngineSupport,
		ModelFileRole,
		ParamType,
		type ParamValues,
		recommendParams,
		RunStatus
	} from '@loadout/shared';
	import Copy from '@lucide/svelte/icons/copy';
	import Gauge from '@lucide/svelte/icons/gauge';
	import Play from '@lucide/svelte/icons/play';
	import Save from '@lucide/svelte/icons/save';
	import SlidersHorizontal from '@lucide/svelte/icons/sliders-horizontal';
	import Square from '@lucide/svelte/icons/square';
	import { onMount, tick, untrack } from 'svelte';
	import EstimatePanel from '#lib/components/EstimatePanel.svelte';
	import { api } from '#lib/services/api.ts';
	import { benchStore } from '#lib/stores/bench.svelte.ts';
	import { enginesStore } from '#lib/stores/engines.svelte.ts';
	import { hardwareStore } from '#lib/stores/hardware.svelte.ts';
	import { libraryStore } from '#lib/stores/library.svelte.ts';
	import { profilesStore } from '#lib/stores/profiles.svelte.ts';
	import { type LaunchSettings, runStore } from '#lib/stores/run.svelte.ts';
	import { formatBytes } from '#lib/utils/format.ts';

	const STORAGE_PREFIX = 'loadout.launch.';

	interface SavedLaunch extends LaunchSettings {
		installId: string;
	}

	// values of the profile picker that are not saved profiles
	const LAST_USED = 'last';
	const RECOMMENDED = 'recommended';

	let modelId = $state('');
	let installId = $state('');
	let params = $state<ParamValues>({});
	let sidecarPaths = $state<string[]>([]);
	let extraArgs = $state('');
	let logPane = $state<HTMLPreElement>();
	let benchKind = $state<BenchKind>(BenchKind.SERVER);
	let promptTokens = $state(1024);
	let genTokens = $state(128);
	let repetitions = $state(3);
	let profileChoice = $state(LAST_USED);
	let profileName = $state('');
	let findMaxContext = $state(false);
	// per engine install: why it cannot run the chosen model
	let support = $state<EngineSupport>({});

	const models = $derived((libraryStore.library?.models ?? []).filter((model) => model.complete));
	const model = $derived(models.find((item) => item.id === modelId));
	const installs = $derived(enginesStore.installs);
	const engine = $derived(enginesStore.engineOf(installId));

	onMount(() => {
		void libraryStore.load();
	});

	// first choice of model: the one sent from the Models page, else the running one
	$effect(() => {
		if (modelId !== '' || models.length === 0) return;
		const wanted = runStore.draftModelId ?? runStore.state?.modelId;
		modelId = models.find((item) => item.id === wanted)?.id ?? models[0].id;
		runStore.draftModelId = null;
	});

	// a model brings back the settings it was last launched with
	$effect(() => {
		const id = modelId;
		const specs = engine?.params;
		if (id === '' || installs.length === 0) return;
		untrack(() => {
			let saved: SavedLaunch | null = null;
			try {
				saved = JSON.parse(
					localStorage.getItem(STORAGE_PREFIX + id) ?? 'null'
				) as SavedLaunch | null;
			} catch {
				// unreadable entry: use the defaults
			}
			if (!installs.some((item) => item.id === installId)) {
				installId = installs.find((item) => item.id === saved?.installId)?.id ?? installs[0].id;
			}
			apply(runStore.draftSettings ?? saved);
			runStore.draftSettings = null;
			profileChoice = LAST_USED;
		});
	});

	// an engine may take only some models, and asking it can take a few seconds
	$effect(() => {
		const id = modelId;
		const count = installs.length;
		support = {};
		if (id === '' || count === 0) return;
		api.engineSupport(id).then(
			(found) => {
				if (modelId === id) support = found;
			},
			() => {
				// the launch itself reports the reason
			}
		);
	});
	const blocked = $derived(support[installId] ?? null);

	const defaults = $derived(
		Object.fromEntries((engine?.params ?? []).map((spec) => [spec.key, spec.default]))
	);
	const profiles = $derived(engine ? profilesStore.of(modelId, engine.id) : []);
	const sidecarBytes = $derived(
		(model?.sidecars ?? [])
			.filter((file) => sidecarPaths.includes(file.path))
			.reduce((sum, file) => sum + file.sizeBytes, 0)
	);

	// Fills the form; settings the source does not name fall back to the engine defaults.
	function apply(settings: Partial<LaunchSettings> | null) {
		const known = new Set(engine?.params.map((spec) => spec.key));
		const wanted = Object.entries(settings?.params ?? {}).filter(([key]) => known.has(key));
		params = { ...defaults, ...Object.fromEntries(wanted) };
		const files = new Set((model?.sidecars ?? []).map((file) => file.path));
		sidecarPaths = (settings?.sidecarPaths ?? []).filter((file) => files.has(file));
		extraArgs = settings?.extraArgs ?? '';
	}

	function chooseProfile() {
		if (profileChoice === LAST_USED) return;
		if (profileChoice === RECOMMENDED) {
			if (model && hardwareStore.info) {
				apply({ params: recommendParams(model, hardwareStore.info), sidecarPaths, extraArgs });
			}
			return;
		}
		const profile = profiles.find((item) => String(item.id) === profileChoice);
		if (profile) apply(profile);
	}

	async function saveProfile() {
		if (!engine) return;
		const saved = await profilesStore.save({
			modelId,
			engine: engine.id,
			name: profileName,
			params,
			sidecarPaths,
			extraArgs
		});
		if (saved) {
			profileChoice = String(saved.id);
			profileName = '';
		}
	}

	function tune() {
		save();
		void benchStore.tune({
			installId,
			modelId,
			params,
			sidecarPaths,
			extraArgs,
			promptTokens,
			genTokens,
			findMaxContext
		});
	}

	$effect(() => {
		// read the length so new lines trigger the scroll
		if (runStore.log.length >= 0 && logPane) {
			void tick().then(() => {
				if (logPane) logPane.scrollTop = logPane.scrollHeight;
			});
		}
	});

	function start(event: SubmitEvent) {
		event.preventDefault();
		const launch = { installId, modelId, params, sidecarPaths, extraArgs };
		save();
		void runStore.start(launch);
	}

	function save() {
		localStorage.setItem(
			STORAGE_PREFIX + modelId,
			JSON.stringify({ installId, params, sidecarPaths, extraArgs } satisfies SavedLaunch)
		);
	}

	function benchmark() {
		save();
		void benchStore.start({
			installId,
			modelId,
			params,
			sidecarPaths,
			extraArgs,
			kind: benchKind,
			promptTokens,
			genTokens,
			repetitions
		});
	}

	// one file per kind: a second vision projector or lookup table replaces the first
	function toggleSidecar(file: { path: string; role: ModelFileRole }, on: boolean) {
		const sameRole = new Set(
			(model?.sidecars ?? []).filter((item) => item.role === file.role).map((item) => item.path)
		);
		const others = sidecarPaths.filter((item) => !sameRole.has(item));
		sidecarPaths = on ? [...others, file.path] : others;
	}

	const run = $derived(runStore.state);
	const STATUS: Record<RunStatus, { label: string; tone: string }> = {
		[RunStatus.STOPPED]: { label: 'Stopped', tone: 'bg-faint' },
		[RunStatus.STARTING]: { label: 'Loading the model', tone: 'bg-warn animate-pulse' },
		[RunStatus.RUNNING]: { label: 'Running', tone: 'bg-good' },
		[RunStatus.FAILED]: { label: 'Failed', tone: 'bg-bad' }
	};
	const ROLE_LABEL: Record<string, string> = {
		[ModelFileRole.MMPROJ]: 'Vision projector',
		[ModelFileRole.ENGRAM]: 'Lookup table'
	};

	const control =
		'w-full rounded-lg border border-line bg-panel px-3 py-2 text-ink placeholder:text-faint disabled:opacity-60';
</script>

<h1 class="mb-6 text-4xl">Run</h1>

{#if run}
	<div class="mb-8 rounded-xl border border-line bg-panel px-6 py-5">
		<div class="flex flex-wrap items-center gap-x-4 gap-y-2">
			<span class={['size-2.5 rounded-full', STATUS[run.status].tone]} aria-hidden="true"></span>
			<p class="text-lg font-medium" role="status">
				{STATUS[run.status].label}{run.modelName ? `: ${run.modelName}` : ''}
			</p>
			{#if run.url && run.status === RunStatus.RUNNING}
				<code class="rounded bg-raised px-2 py-1 text-sm">{run.url}</code>
				<button
					type="button"
					class="flex items-center gap-1.5 text-sm text-dim hover:text-ink"
					onclick={() => navigator.clipboard.writeText(run.url ?? '')}
				>
					<Copy class="size-4" aria-hidden="true" />
					Copy
				</button>
			{/if}
			{#if benchStore.running}
				<span class="ml-auto text-sm text-dim"
					>Started by a benchmark. Cancel it under Activity.</span
				>
			{:else if runStore.active}
				<button
					type="button"
					disabled={runStore.busy}
					class="ml-auto flex items-center gap-2 rounded-lg border border-line px-4 py-2 hover:border-bad hover:text-bad disabled:opacity-60"
					onclick={() => runStore.stop()}
				>
					<Square class="size-4" aria-hidden="true" />
					Stop
				</button>
			{/if}
		</div>
		{#if run.error}
			<p class="mt-3 text-bad" role="alert">{run.error}. The log below has the details.</p>
		{/if}
	</div>
{/if}

{#if runStore.error}
	<p class="mb-6 text-bad" role="alert">{runStore.error}</p>
{/if}

{#if libraryStore.library && models.length === 0}
	<p class="text-dim">
		No models on this machine yet. <a class="text-accent hover:underline" href="#/discover"
			>Find one in Discover.</a
		>
	</p>
{:else if enginesStore.loaded && installs.length === 0}
	<p class="text-dim">
		No engine is installed. <a class="text-accent hover:underline" href="#/engines"
			>Install one in Engines.</a
		>
	</p>
{:else if models.length > 0 && installs.length > 0}
	<form class="flex flex-col gap-6" onsubmit={start}>
		<fieldset class="grid gap-5 md:grid-cols-2" disabled={runStore.active}>
			<label class="flex flex-col gap-2">
				<span class="font-medium">Model</span>
				<select class={control} bind:value={modelId}>
					{#each models as item (item.id)}
						<option value={item.id}>
							{item.name}
							{item.quant ?? ''} ({formatBytes(item.sizeBytes)})
						</option>
					{/each}
				</select>
			</label>
			<label class="flex flex-col gap-2">
				<span class="font-medium">Engine</span>
				<select class={control} bind:value={installId}>
					{#each enginesStore.engines as item (item.id)}
						{#each item.installs as install (install.id)}
							<option value={install.id}>
								{item.name}
								{install.version}
								{install.variant ?? ''}
								{support[install.id] ? '(cannot run this model)' : ''}
							</option>
						{/each}
					{/each}
				</select>
			</label>
		</fieldset>

		{#if blocked !== null}
			<p class="rounded-xl border border-warn/40 bg-panel px-5 py-4 text-warn" role="status">
				This engine cannot run this model. <span class="text-ink">{blocked}</span>
			</p>
		{/if}

		{#if model && model.sidecars.length > 0}
			<fieldset disabled={runStore.active}>
				<legend class="mb-2 font-medium">Extra files</legend>
				<div class="flex flex-col gap-2">
					{#each model.sidecars as file (file.path)}
						<label class="flex items-center gap-3">
							<input
								type="checkbox"
								class="size-4 accent-(--color-accent)"
								checked={sidecarPaths.includes(file.path)}
								onchange={(event) => toggleSidecar(file, event.currentTarget.checked)}
							/>
							<span>
								{ROLE_LABEL[file.role]}
								<span class="font-mono text-sm text-dim">{file.name}</span>
								<span class="text-dim">({formatBytes(file.sizeBytes)})</span>
							</span>
						</label>
					{/each}
				</div>
			</fieldset>
		{/if}

		{#if engine}
			<fieldset class="flex flex-wrap items-end gap-3" disabled={runStore.active}>
				<label class="flex min-w-64 flex-col gap-2">
					<span class="font-medium">Settings from</span>
					<select class={control} bind:value={profileChoice} onchange={chooseProfile}>
						<option value={LAST_USED}>Last used</option>
						<option value={RECOMMENDED}>Recommended for this machine</option>
						{#each profiles as profile (profile.id)}
							<option value={String(profile.id)}>{profile.name}</option>
						{/each}
					</select>
				</label>
				<label class="flex w-56 flex-col gap-2">
					<span class="text-sm text-dim">Save the settings below as</span>
					<input
						class={control}
						type="text"
						maxlength="60"
						placeholder="Profile name"
						bind:value={profileName}
					/>
				</label>
				<button
					type="button"
					disabled={profileName.trim() === ''}
					class="flex items-center gap-2 rounded-lg border border-line px-4 py-2 hover:border-accent hover:text-accent disabled:opacity-60"
					onclick={saveProfile}
				>
					<Save class="size-4" aria-hidden="true" />
					Save profile
				</button>
				{#if profilesStore.error}
					<p class="w-full text-bad" role="alert">{profilesStore.error}</p>
				{/if}
			</fieldset>

			<fieldset disabled={runStore.active}>
				<legend class="mb-3 font-medium">Launch parameters</legend>
				<div class="grid gap-x-5 gap-y-4 sm:grid-cols-2 lg:grid-cols-3">
					{#each engine.params as spec (spec.key)}
						<label class="flex flex-col gap-1.5" title={spec.help}>
							<span class="text-sm text-dim">{spec.label}</span>
							{#if spec.type === ParamType.INT}
								<input
									class={control}
									type="number"
									min={spec.min}
									max={spec.max}
									placeholder="Engine default"
									value={params[spec.key] ?? ''}
									oninput={(event) => {
										const text = event.currentTarget.value;
										params[spec.key] = text === '' ? null : Number(text);
									}}
								/>
							{:else}
								<select
									class={control}
									value={params[spec.key] ?? ''}
									onchange={(event) => (params[spec.key] = event.currentTarget.value || null)}
								>
									<option value="">Engine default</option>
									{#each spec.options ?? [] as option (option)}
										<option value={option}>{option}</option>
									{/each}
								</select>
							{/if}
						</label>
					{/each}
				</div>
				<label class="mt-4 flex flex-col gap-1.5">
					<span class="text-sm text-dim">Extra arguments, passed to the engine as written</span>
					<input
						class="{control} font-mono text-sm"
						type="text"
						spellcheck="false"
						placeholder="--load-mode dio --lazy-mode on"
						bind:value={extraArgs}
					/>
				</label>
			</fieldset>
			{#if model}
				<EstimatePanel {model} engine={engine.id} {params} {sidecarBytes} />
			{/if}
		{/if}

		{#if !runStore.active || benchStore.running}
			<div class="flex flex-wrap items-end gap-x-8 gap-y-5 border-t border-line pt-6">
				<button
					type="submit"
					disabled={runStore.busy || benchStore.running || !model || !engine || blocked !== null}
					class="flex items-center gap-2 rounded-lg bg-accent px-5 py-2.5 font-medium text-accent-ink disabled:opacity-60"
				>
					<Play class="size-4" aria-hidden="true" />
					Launch
				</button>

				<fieldset class="flex flex-wrap items-end gap-3" disabled={benchStore.running}>
					<legend class="sr-only">Benchmark</legend>
					<label class="flex flex-col gap-1.5">
						<span class="text-sm text-dim">Method</span>
						<select class={control} bind:value={benchKind}>
							<option value={BenchKind.SERVER}>Through the server</option>
							{#if engine?.nativeBench}
								<option value={BenchKind.NATIVE}>Engine's own tool</option>
							{/if}
						</select>
					</label>
					<label class="flex w-28 flex-col gap-1.5">
						<span class="text-sm text-dim">Prompt tokens</span>
						<input class={control} type="number" min="16" max="65536" bind:value={promptTokens} />
					</label>
					<label class="flex w-28 flex-col gap-1.5">
						<span class="text-sm text-dim">Answer tokens</span>
						<input class={control} type="number" min="16" max="4096" bind:value={genTokens} />
					</label>
					<label class="flex w-20 flex-col gap-1.5">
						<span class="text-sm text-dim">Runs</span>
						<input class={control} type="number" min="1" max="10" bind:value={repetitions} />
					</label>
					<button
						type="button"
						disabled={!model || !engine || blocked !== null}
						class="flex items-center gap-2 rounded-lg border border-line px-5 py-2.5 font-medium hover:border-accent hover:text-accent disabled:opacity-60"
						onclick={benchmark}
					>
						<Gauge class="size-4" aria-hidden="true" />
						{benchStore.running ? 'Working...' : 'Benchmark'}
					</button>
					<button
						type="button"
						disabled={!model || !engine || blocked !== null}
						title="Tries several settings, measures each and saves the fastest as the Tuned profile"
						class="flex items-center gap-2 rounded-lg border border-line px-5 py-2.5 font-medium hover:border-accent hover:text-accent disabled:opacity-60"
						onclick={tune}
					>
						<SlidersHorizontal class="size-4" aria-hidden="true" />
						Tune
					</button>
					<label class="flex items-center gap-2 py-2.5 text-sm text-dim">
						<input
							type="checkbox"
							class="size-4 accent-(--color-accent)"
							bind:checked={findMaxContext}
						/>
						Tune also looks for the largest context
					</label>
				</fieldset>
			</div>
			{#if benchStore.error}
				<p class="text-bad" role="alert">{benchStore.error}</p>
			{:else if benchKind === BenchKind.NATIVE}
				<p class="text-sm text-dim">
					The engine's own tool ignores context size, parallel slots, extra files and extra
					arguments.
				</p>
			{/if}
		{/if}
	</form>
{/if}

{#if run?.command}
	<h2 class="mt-10 mb-2 text-lg">Command</h2>
	<pre
		class="overflow-x-auto rounded-xl border border-line bg-panel px-4 py-3 text-xs whitespace-pre-wrap break-all text-dim">{run.command}</pre>
{/if}

{#if runStore.log.length > 0}
	<h2 class="mt-8 mb-2 text-lg">Engine log</h2>
	<pre
		bind:this={logPane}
		class="h-96 overflow-auto rounded-xl border border-line bg-panel px-4 py-3 text-xs leading-5 text-dim"
		aria-label="Engine log">{runStore.log.join('\n')}</pre>
{/if}
