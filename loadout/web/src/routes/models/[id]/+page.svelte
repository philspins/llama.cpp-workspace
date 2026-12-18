<script lang="ts">
	import {
		type HfRepo,
		ModelFileRole,
		type ParamValues,
		type Profile,
		ProfileKind,
		recommendParams
	} from '@loadout/shared';
	import ArrowLeft from '@lucide/svelte/icons/arrow-left';
	import Check from '@lucide/svelte/icons/check';
	import Play from '@lucide/svelte/icons/play';
	import Trash2 from '@lucide/svelte/icons/trash-2';
	import { onMount } from 'svelte';
	import { page } from '$app/state';
	import EstimatePanel from '#lib/components/EstimatePanel.svelte';
	import { api } from '#lib/services/api.ts';
	import { benchStore } from '#lib/stores/bench.svelte.ts';
	import { enginesStore } from '#lib/stores/engines.svelte.ts';
	import { hardwareStore } from '#lib/stores/hardware.svelte.ts';
	import { libraryStore } from '#lib/stores/library.svelte.ts';
	import { profilesStore } from '#lib/stores/profiles.svelte.ts';
	import { type LaunchSettings, runStore } from '#lib/stores/run.svelte.ts';
	import { formatBytes, formatContext } from '#lib/utils/format.ts';

	const ROLE_LABEL: Record<ModelFileRole, string> = {
		[ModelFileRole.WEIGHTS]: 'Weights',
		[ModelFileRole.MMPROJ]: 'Vision projector',
		[ModelFileRole.ENGRAM]: 'Lookup table'
	};

	onMount(() => {
		void libraryStore.load();
	});

	const model = $derived(libraryStore.library?.models.find((item) => item.id === page.params.id));
	// estimates are for the first installed engine
	const engine = $derived(
		enginesStore.engines.find((item) => item.installs.length > 0) ?? enginesStore.engines[0]
	);
	const recommended = $derived(
		model && hardwareStore.info ? recommendParams(model, hardwareStore.info) : null
	);
	const profiles = $derived(model ? profilesStore.of(model.id) : []);
	const results = $derived(
		(benchStore.results ?? []).filter((result) => result.modelId === model?.id)
	);
	const siblings = $derived(
		(libraryStore.library?.models ?? []).filter(
			(item) => item.name === model?.name && item.id !== model?.id
		)
	);
	const facts = $derived(
		model
			? [
					model.quant,
					model.bitDepth ? `${model.bitDepth}-bit` : null,
					model.metadata?.sizeLabel,
					model.metadata?.architecture,
					model.metadata?.contextLength
						? `${formatContext(model.metadata.contextLength)} context`
						: null,
					model.metadata?.blockCount ? `${model.metadata.blockCount} layers` : null,
					model.metadata?.expertCount ? `${model.metadata.expertCount} experts` : null,
					model.metadata?.license
				].filter(Boolean)
			: []
	);

	// the other quantizations of the repo this model came from
	let repo = $state<HfRepo | null>(null);
	$effect(() => {
		const id = model?.repo;
		repo = null;
		if (!id) return;
		api.hfRepo(id).then(
			(found) => {
				if (model?.repo === id) repo = found;
			},
			() => {
				// offline or a repo that is gone: the local facts still show
			}
		);
	});

	function paramText(values: ParamValues, engineId = engine?.id): string {
		const specs = enginesStore.engines.find((item) => item.id === engineId)?.params ?? [];
		return (
			Object.entries(values)
				.filter(([, value]) => value !== null)
				.map(([key, value]) => `${specs.find((spec) => spec.key === key)?.label ?? key} ${value}`)
				.join(', ') || 'Engine defaults'
		);
	}

	function openInRun(settings: LaunchSettings) {
		if (!model) return;
		runStore.draftModelId = model.id;
		runStore.draftSettings = settings;
	}

	const number = (value: number) =>
		value >= 100 ? Math.round(value).toLocaleString('en-US') : value.toFixed(1);
	const day = (iso: string) => new Date(iso).toLocaleDateString('en-CA');
	const openButton =
		'flex shrink-0 items-center gap-2 rounded-lg bg-accent px-4 py-2 font-medium text-accent-ink';
</script>

<a class="mb-4 inline-flex items-center gap-2 text-dim hover:text-ink" href="#/">
	<ArrowLeft class="size-4" aria-hidden="true" />
	Models
</a>

{#if !libraryStore.library}
	<p class="text-dim">Scanning model folders...</p>
{:else if !model}
	<p class="text-dim">This model is no longer on this machine.</p>
{:else}
	<h1 class="mb-2 text-3xl break-all">{model.name}</h1>
	<p class="mb-1 text-dim">{facts.join(' \u00b7 ')}</p>
	<p class="mb-8 font-mono text-sm break-all text-faint">{model.dir}</p>

	<section class="mb-10" aria-labelledby="recommended-heading">
		<div class="mb-3 flex flex-wrap items-center justify-between gap-3">
			<div>
				<h2 id="recommended-heading" class="text-xl">Recommended settings</h2>
				{#if recommended}
					<p class="mt-1 text-dim">{paramText(recommended)}</p>
				{/if}
			</div>
			{#if recommended}
				<a
					href="#/run"
					class={openButton}
					onclick={() => openInRun({ params: recommended ?? {}, sidecarPaths: [], extraArgs: '' })}
				>
					<Play class="size-4" aria-hidden="true" />
					Open in Run
				</a>
			{/if}
		</div>
		{#if recommended && engine}
			<EstimatePanel {model} engine={engine.id} params={recommended} />
		{:else}
			<p class="text-dim">Reading this machine's hardware...</p>
		{/if}
	</section>

	<section class="mb-10" aria-labelledby="profiles-heading">
		<h2 id="profiles-heading" class="mb-3 text-xl">Saved profiles</h2>
		{#if profiles.length === 0}
			<p class="rounded-xl border border-dashed border-line px-6 py-6 text-dim">
				None yet. Save one on the Run page, or use Tune there to find the fastest settings.
			</p>
		{:else}
			<div class="flex flex-col gap-3">
				{#each profiles as profile (profile.id)}
					{@render profileCard(profile)}
				{/each}
			</div>
		{/if}
	</section>

	<section class="mb-10" aria-labelledby="quants-heading">
		<h2 id="quants-heading" class="mb-3 text-xl">Quantizations</h2>
		<div class="overflow-x-auto rounded-xl border border-line bg-panel">
			<table class="w-full text-sm">
				<thead class="text-left text-faint">
					<tr>
						<th class="px-5 py-3 font-normal">Quant</th>
						<th class="px-3 py-3 font-normal">Bits</th>
						<th class="px-3 py-3 text-right font-normal">Size</th>
						<th class="px-5 py-3 font-normal">Where</th>
					</tr>
				</thead>
				<tbody>
					{#if repo}
						{#each repo.variants as variant (variant.key)}
							<tr class="border-t border-line/60">
								<td class="px-5 py-3 font-mono">{variant.quant ?? variant.name}</td>
								<td class="px-3 py-3 text-dim">
									{variant.bitDepth ? `${variant.bitDepth}-bit` : ''}
								</td>
								<td class="px-3 py-3 text-right tabular-nums">{formatBytes(variant.sizeBytes)}</td>
								<td class="px-5 py-3">
									{#if variant.local}
										<span class="inline-flex items-center gap-1.5 text-good">
											<Check class="size-4" aria-hidden="true" />
											On this machine{variant.quant === model.quant ? ' (this one)' : ''}
										</span>
									{:else}
										<span class="text-dim">On Hugging Face</span>
									{/if}
								</td>
							</tr>
						{/each}
					{:else}
						{#each [model, ...siblings] as item (item.id)}
							<tr class="border-t border-line/60">
								<td class="px-5 py-3 font-mono">
									{#if item.id === model.id}
										{item.quant ?? 'Unknown'}
									{:else}
										<a class="text-accent hover:underline" href="#/models/{item.id}">
											{item.quant ?? 'Unknown'}
										</a>
									{/if}
								</td>
								<td class="px-3 py-3 text-dim">{item.bitDepth ? `${item.bitDepth}-bit` : ''}</td>
								<td class="px-3 py-3 text-right tabular-nums">{formatBytes(item.sizeBytes)}</td>
								<td class="px-5 py-3 text-good">
									On this machine{item.id === model.id ? ' (this one)' : ''}
								</td>
							</tr>
						{/each}
					{/if}
				</tbody>
			</table>
		</div>
		{#if model.repo}
			<p class="mt-3 text-sm text-dim">
				Download other quantizations from
				<a class="text-accent hover:underline" href="#/discover/{model.repo}">{model.repo}</a>.
			</p>
		{:else}
			<p class="mt-3 text-sm text-dim">
				The Hugging Face repo of this file is not known, so only local files are listed.
			</p>
		{/if}
	</section>

	<section class="mb-10" aria-labelledby="files-heading">
		<h2 id="files-heading" class="mb-3 text-xl">Files</h2>
		<ul class="rounded-xl border border-line bg-panel text-sm">
			{#each [...model.files, ...model.sidecars] as file (file.path)}
				<li class="flex items-center gap-4 border-b border-line/60 px-5 py-3 last:border-b-0">
					<span class="min-w-0 flex-1 font-mono break-all" title={file.path}>{file.name}</span>
					<span class="shrink-0 text-dim">{ROLE_LABEL[file.role]}</span>
					<span class="w-20 shrink-0 text-right tabular-nums">{formatBytes(file.sizeBytes)}</span>
				</li>
			{/each}
		</ul>
	</section>

	<section aria-labelledby="bench-heading">
		<h2 id="bench-heading" class="mb-3 text-xl">Benchmarks</h2>
		{#if results.length === 0}
			<p class="rounded-xl border border-dashed border-line px-6 py-6 text-dim">
				Not measured yet. Start a benchmark on the Run page.
			</p>
		{:else}
			<div class="overflow-x-auto rounded-xl border border-line bg-panel">
				<table class="w-full text-sm">
					<thead class="text-left text-faint">
						<tr>
							<th class="px-5 py-3 font-normal">#</th>
							<th class="px-3 py-3 font-normal">When</th>
							<th class="px-3 py-3 font-normal">Engine</th>
							<th class="px-3 py-3 font-normal">Parameters</th>
							<th class="px-3 py-3 text-right font-normal">Generation</th>
							<th class="px-5 py-3 text-right font-normal">Prompt</th>
						</tr>
					</thead>
					<tbody>
						{#each results.slice(0, 10) as result (result.id)}
							<tr class="border-t border-line/60 align-top">
								<td class="px-5 py-3 text-dim tabular-nums">{result.id}</td>
								<td class="px-3 py-3 whitespace-nowrap text-dim">{day(result.createdAt)}</td>
								<td class="px-3 py-3 whitespace-nowrap">
									{result.engine}
									{result.engineVersion}
									{result.engineVariant ?? ''}
								</td>
								<td class="px-3 py-3 text-dim">{paramText(result.params, result.engine)}</td>
								<td class="px-3 py-3 text-right font-medium whitespace-nowrap tabular-nums">
									{number(result.genTps)} <span class="font-normal text-dim">tok/s</span>
								</td>
								<td class="px-5 py-3 text-right whitespace-nowrap tabular-nums">
									{number(result.promptTps)} <span class="text-dim">tok/s</span>
								</td>
							</tr>
						{/each}
					</tbody>
				</table>
			</div>
			<p class="mt-3 text-sm text-dim">
				{results.length > 10 ? `The newest 10 of ${results.length}. ` : ''}
				<a class="text-accent hover:underline" href="#/benchmarks"
					>Compare on the Benchmarks page.</a
				>
			</p>
		{/if}
	</section>
{/if}

{#snippet profileCard(profile: Profile)}
	<article class="rounded-xl border border-line bg-panel px-5 py-4">
		<div class="flex flex-wrap items-center gap-3">
			<h3 class="font-medium">{profile.name}</h3>
			{#if profile.kind === ProfileKind.TUNED}
				<span class="rounded-full border border-line px-2.5 py-0.5 text-xs text-dim">
					found by Tune
				</span>
			{/if}
			<span class="text-sm text-dim">{profile.engine}, saved {day(profile.updatedAt)}</span>
			<div class="ml-auto flex items-center gap-2">
				<button
					type="button"
					class="rounded p-2 text-faint hover:text-bad"
					aria-label="Delete profile {profile.name}"
					onclick={() => profilesStore.remove(profile.id)}
				>
					<Trash2 class="size-4" aria-hidden="true" />
				</button>
				<a href="#/run" class={openButton} onclick={() => openInRun(profile)}>
					<Play class="size-4" aria-hidden="true" />
					Open in Run
				</a>
			</div>
		</div>
		<p class="mt-2 text-sm text-dim">
			{paramText(profile.params, profile.engine)}
			{#if profile.extraArgs}<span class="font-mono text-xs">{profile.extraArgs}</span>{/if}
		</p>
		{#if profile.note}
			<p class="mt-1 text-sm">{profile.note}</p>
		{/if}
	</article>
{/snippet}
