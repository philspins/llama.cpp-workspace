<script lang="ts">
	import RefreshCw from '@lucide/svelte/icons/refresh-cw';
	import { onMount } from 'svelte';
	import MachineSummary from '#lib/components/MachineSummary.svelte';
	import ModelCard from '#lib/components/ModelCard.svelte';
	import RecommendedModels from '#lib/components/RecommendedModels.svelte';
	import { hardwareStore } from '#lib/stores/hardware.svelte.ts';
	import { libraryStore } from '#lib/stores/library.svelte.ts';
	import { formatBytes } from '#lib/utils/format.ts';

	onMount(() => {
		void libraryStore.load();
	});

	const library = $derived(libraryStore.library);
	const totalBytes = $derived(
		(library?.models ?? []).reduce(
			(sum, model) => sum + model.sizeBytes,
			(library?.looseFiles ?? []).reduce((sum, file) => sum + file.sizeBytes, 0)
		)
	);
</script>

<h1 class="mb-4 text-4xl">Models</h1>

{#if hardwareStore.info}
	<MachineSummary info={hardwareStore.info} />
{:else if hardwareStore.error}
	<p class="text-bad" role="alert">Could not read this machine's hardware: {hardwareStore.error}</p>
{:else}
	<p class="text-dim">Reading this machine's hardware...</p>
{/if}

<section class="mt-10" aria-labelledby="library-heading">
	<div class="mb-4 flex items-end justify-between gap-4">
		<div>
			<h2 id="library-heading" class="text-xl">On this machine</h2>
			{#if library && library.models.length > 0}
				<p class="mt-1 text-dim">
					{library.models.length}
					{library.models.length === 1 ? 'model' : 'models'}, {formatBytes(totalBytes)} of weights
				</p>
			{/if}
		</div>
		<button
			type="button"
			class="flex items-center gap-2 rounded-lg border border-line px-3 py-2 text-dim hover:text-ink disabled:opacity-60"
			disabled={libraryStore.loading}
			onclick={() => libraryStore.load(true)}
		>
			<RefreshCw class={['size-4', libraryStore.loading && 'animate-spin']} aria-hidden="true" />
			Rescan
		</button>
	</div>

	{#if libraryStore.error}
		<p class="text-bad" role="alert">Could not scan the model folders: {libraryStore.error}</p>
	{:else if !library}
		<p class="text-dim">Scanning model folders...</p>
	{:else if library.models.length === 0}
		<p class="rounded-xl border border-dashed border-line px-6 py-8 text-dim">
			No models yet. GGUF files in
			{#each library.roots as root, i (root.path)}{i > 0 ? ' or ' : ' '}<span
					class="font-mono text-sm text-ink">{root.path}</span
				>{/each}
			show up here.
		</p>
	{:else}
		<div class="flex flex-col gap-3">
			{#each library.models as model (model.id)}
				<ModelCard {model} />
			{/each}
		</div>
	{/if}

	{#if library && library.looseFiles.length > 0}
		<h3 class="mt-8 mb-2 font-medium">Files that match no model</h3>
		<ul class="rounded-xl border border-line bg-panel text-sm">
			{#each library.looseFiles as file (file.path)}
				<li class="flex justify-between gap-4 border-b border-line/60 px-6 py-3 last:border-b-0">
					<span class="font-mono break-all" title={file.path}>{file.name}</span>
					<span class="shrink-0 text-dim tabular-nums">{formatBytes(file.sizeBytes)}</span>
				</li>
			{/each}
		</ul>
	{/if}
</section>

{#if hardwareStore.info}
	<RecommendedModels hardware={hardwareStore.info} />
{/if}
