<script lang="ts">
	import { type EngineInfo, type EngineRelease, JobStatus } from '@loadout/shared';
	import Download from '@lucide/svelte/icons/download';
	import Trash2 from '@lucide/svelte/icons/trash-2';
	import X from '@lucide/svelte/icons/x';
	import { SvelteMap } from 'svelte/reactivity';
	import { api } from '#lib/services/api.ts';
	import { enginesStore } from '#lib/stores/engines.svelte.ts';
	import { runStore } from '#lib/stores/run.svelte.ts';
	import { formatBytes } from '#lib/utils/format.ts';

	interface ReleaseState {
		releases: EngineRelease[] | null;
		loading: boolean;
		version: string;
		variant: string;
	}

	const releaseStates = new SvelteMap<string, ReleaseState>();
	let error = $state<string | null>(null);

	const fail = (cause: unknown) => (error = cause instanceof Error ? cause.message : String(cause));

	const recommendedOf = (release: EngineRelease) =>
		(release.assets.find((asset) => asset.recommended) ?? release.assets[0])?.variant ?? '';

	async function loadReleases(engine: EngineInfo) {
		releaseStates.set(engine.id, { releases: null, loading: true, version: '', variant: '' });
		try {
			const releases = await api.engineReleases(engine.id);
			releaseStates.set(engine.id, {
				releases,
				loading: false,
				version: releases[0]?.version ?? '',
				variant: releases[0] ? recommendedOf(releases[0]) : ''
			});
			error = null;
		} catch (cause) {
			releaseStates.delete(engine.id);
			fail(cause);
		}
	}

	function setVersion(engineId: string, version: string) {
		const current = releaseStates.get(engineId);
		const release = current?.releases?.find((item) => item.version === version);
		if (!current || !release) return;
		const keep = release.assets.some((asset) => asset.variant === current.variant);
		releaseStates.set(engineId, {
			...current,
			version,
			variant: keep ? current.variant : recommendedOf(release)
		});
	}

	const jobs = $derived([...enginesStore.jobs.values()]);
	const installing = $derived(jobs.some((job) => job.status === JobStatus.RUNNING));

	const control = 'rounded-lg border border-line bg-panel px-3 py-2 text-ink';
</script>

<h1 class="mb-2 text-4xl">Engines</h1>
<p class="mb-8 text-dim">
	The programs that run a model. Loadout can install them or use a build you already have.
</p>

{#if error ?? enginesStore.error}
	<p class="mb-6 text-bad" role="alert">{error ?? enginesStore.error}</p>
{/if}

{#if jobs.length > 0}
	<ul class="mb-8 flex flex-col gap-3">
		{#each jobs as job (job.id)}
			<li class="rounded-xl border border-line bg-panel px-5 py-4">
				<div class="flex items-center justify-between gap-4">
					<p class="font-medium">{job.title}</p>
					{#if job.status !== JobStatus.RUNNING}
						<button
							type="button"
							class="rounded p-1.5 text-dim hover:text-ink"
							aria-label="Dismiss"
							onclick={() => api.dismissJob(job.id).catch(fail)}
						>
							<X class="size-4" aria-hidden="true" />
						</button>
					{/if}
				</div>
				{#if job.status === JobStatus.RUNNING}
					<div class="mt-3 h-1.5 overflow-hidden rounded-full bg-raised">
						<div
							class={['h-full rounded-full bg-accent', job.progress === null && 'animate-pulse']}
							style:width="{(job.progress ?? 1) * 100}%"
						></div>
					</div>
				{/if}
				<p
					class={[
						'mt-2 text-sm',
						job.status === JobStatus.ERROR
							? 'text-bad'
							: job.status === JobStatus.DONE
								? 'text-good'
								: 'text-dim'
					]}
				>
					{job.status === JobStatus.ERROR ? job.error : job.message}
				</p>
			</li>
		{/each}
	</ul>
{/if}

{#each enginesStore.engines as engine (engine.id)}
	{@const releaseState = releaseStates.get(engine.id)}
	{@const release = releaseState?.releases?.find((item) => item.version === releaseState.version)}
	{@const asset = release?.assets.find((item) => item.variant === releaseState?.variant)}
	<section class="mb-10" aria-labelledby="engine-{engine.id}">
		<h2 id="engine-{engine.id}" class="mb-3 text-xl">{engine.name}</h2>

		{#if engine.installs.length === 0}
			<p class="rounded-xl border border-dashed border-line px-5 py-5 text-dim">
				Not installed. Install a release below, or add the folder of your own build in Settings.
			</p>
		{:else}
			<ul class="rounded-xl border border-line bg-panel">
				{#each engine.installs as install (install.id)}
					<li class="flex items-center gap-4 border-b border-line/60 px-5 py-4 last:border-b-0">
						<div class="min-w-0 flex-1">
							<p>
								<span class="font-mono font-medium">{install.version}</span>
								{#if install.variant}<span class="ml-2 text-dim">{install.variant}</span>{/if}
								{#if runStore.active && runStore.state?.installId === install.id}
									<span class="ml-2 text-good">Running</span>
								{/if}
							</p>
							<p class="mt-1 truncate font-mono text-sm text-faint" title={install.dir}>
								{install.dir}
							</p>
						</div>
						{#if install.managed}
							<button
								type="button"
								class="flex shrink-0 items-center gap-2 rounded-lg border border-line px-3 py-2 text-dim hover:border-bad hover:text-bad"
								onclick={() => api.uninstallEngine(install.id).catch(fail)}
							>
								<Trash2 class="size-4" aria-hidden="true" />
								Remove
							</button>
						{:else}
							<span class="shrink-0 text-sm text-faint">Your own build</span>
						{/if}
					</li>
				{/each}
			</ul>
		{/if}

		<div class="mt-4 flex flex-wrap items-center gap-3">
			{#if !releaseState}
				<button
					type="button"
					class="rounded-lg border border-line px-4 py-2 text-dim hover:text-ink"
					onclick={() => loadReleases(engine)}
				>
					Show releases
				</button>
			{:else if releaseState.loading}
				<p class="text-dim">Reading the release list...</p>
			{:else if !release}
				<p class="text-dim">No Windows releases found.</p>
			{:else}
				<label class="flex items-center gap-2">
					<span class="text-dim">Version</span>
					<select
						class={control}
						value={releaseState.version}
						onchange={(event) => setVersion(engine.id, event.currentTarget.value)}
					>
						{#each releaseState.releases ?? [] as item (item.version)}
							<option value={item.version}>{item.version}</option>
						{/each}
					</select>
				</label>
				<label class="flex items-center gap-2">
					<span class="text-dim">Build</span>
					<select
						class={control}
						value={releaseState.variant}
						onchange={(event) =>
							releaseStates.set(engine.id, { ...releaseState, variant: event.currentTarget.value })}
					>
						{#each release.assets as item (item.variant)}
							<option value={item.variant}>
								{item.variant}{item.recommended ? ' (best for this machine)' : ''}
							</option>
						{/each}
					</select>
				</label>
				<button
					type="button"
					disabled={installing || !asset}
					class="flex items-center gap-2 rounded-lg bg-accent px-4 py-2 font-medium text-accent-ink disabled:opacity-60"
					onclick={() =>
						api.installEngine(engine.id, releaseState.version, releaseState.variant).catch(fail)}
				>
					<Download class="size-4" aria-hidden="true" />
					Install {asset ? formatBytes(asset.sizeBytes) : ''}
				</button>
			{/if}
		</div>
	</section>
{/each}
