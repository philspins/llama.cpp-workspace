<script lang="ts">
	import { ModelFileRole, ParamType, type ParamValues, RunStatus } from '@loadout/shared';
	import Copy from '@lucide/svelte/icons/copy';
	import Play from '@lucide/svelte/icons/play';
	import Square from '@lucide/svelte/icons/square';
	import { onMount, tick, untrack } from 'svelte';
	import { enginesStore } from '#lib/stores/engines.svelte.ts';
	import { libraryStore } from '#lib/stores/library.svelte.ts';
	import { runStore } from '#lib/stores/run.svelte.ts';
	import { formatBytes } from '#lib/utils/format.ts';

	const STORAGE_PREFIX = 'loadout.launch.';

	interface SavedLaunch {
		installId: string;
		params: ParamValues;
		sidecarPaths: string[];
		extraArgs: string;
	}

	let modelId = $state('');
	let installId = $state('');
	let params = $state<ParamValues>({});
	let sidecarPaths = $state<string[]>([]);
	let extraArgs = $state('');
	let logPane = $state<HTMLPreElement>();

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
			const defaults = Object.fromEntries((specs ?? []).map((spec) => [spec.key, spec.default]));
			params = { ...defaults, ...(saved?.params ?? {}) };
			const known = new Set((model?.sidecars ?? []).map((file) => file.path));
			sidecarPaths = (saved?.sidecarPaths ?? []).filter((file) => known.has(file));
			extraArgs = saved?.extraArgs ?? '';
		});
	});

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
		localStorage.setItem(
			STORAGE_PREFIX + modelId,
			JSON.stringify({ installId, params, sidecarPaths, extraArgs } satisfies SavedLaunch)
		);
		void runStore.start(launch);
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
				<code class="rounded bg-raised px-2 py-1 text-sm">{run.url}/v1</code>
				<button
					type="button"
					class="flex items-center gap-1.5 text-sm text-dim hover:text-ink"
					onclick={() => navigator.clipboard.writeText(`${run.url}/v1`)}
				>
					<Copy class="size-4" aria-hidden="true" />
					Copy
				</button>
			{/if}
			{#if runStore.active}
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
							</option>
						{/each}
					{/each}
				</select>
			</label>
		</fieldset>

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
		{/if}

		{#if !runStore.active}
			<div>
				<button
					type="submit"
					disabled={runStore.busy || !model || !engine}
					class="flex items-center gap-2 rounded-lg bg-accent px-5 py-2.5 font-medium text-accent-ink disabled:opacity-60"
				>
					<Play class="size-4" aria-hidden="true" />
					Launch
				</button>
			</div>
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
