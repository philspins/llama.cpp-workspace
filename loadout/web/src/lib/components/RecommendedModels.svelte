<script lang="ts">
	import { FitLevel, fitOf, type HardwareInfo, type HfRepo, type HfVariant } from '@loadout/shared';
	import { onMount } from 'svelte';
	import { suggestionsStore } from '#lib/stores/suggestions.svelte.ts';
	import { FIT_LABEL, FIT_TONE } from '#lib/utils/fit.ts';
	import { formatBytes, formatContext, formatParams } from '#lib/utils/format.ts';

	// Trending Hugging Face models with the quantizations that suit this machine.
	let { hardware }: { hardware: HardwareInfo } = $props();

	const MAX_CARDS = 6;
	const MAX_TILES = 4;

	onMount(() => {
		void suggestionsStore.load();
	});

	interface Tile {
		variant: HfVariant;
		fit: FitLevel;
		// the largest one that still fits on the GPU
		best: boolean;
	}

	// Draft models and adapters share a repo with the weights and are far smaller than them.
	const HELPER_SHARE = 0.25;
	// below this, a quantization loses too much quality to recommend
	const MIN_BITS = 3;

	function median(values: number[]): number {
		const sorted = [...values].sort((a, b) => a - b);
		return sorted[Math.floor(sorted.length / 2)] ?? 0;
	}

	// The largest quantizations that fit on the GPU; when none does, the smallest usable ones.
	function tilesOf(repo: HfRepo): Tile[] {
		const floor = median(repo.variants.map((variant) => variant.sizeBytes)) * HELPER_SHARE;
		const usable = repo.variants
			.filter((variant) => variant.addon === null && variant.sizeBytes >= floor)
			.map((variant) => ({ variant, fit: fitOf(variant.sizeBytes, hardware) }))
			.filter((item) => item.fit !== FitLevel.NONE)
			// a repo can hold the same quantization twice, in an older folder
			.filter(
				(item, index, all) =>
					all.findIndex((other) => other.variant.quant === item.variant.quant) === index ||
					item.variant.quant === null
			)
			.sort((a, b) => b.variant.sizeBytes - a.variant.sizeBytes);
		const onGpu = usable.filter((item) => item.fit === FitLevel.GPU);
		if (onGpu.length > 0) {
			return onGpu.slice(0, MAX_TILES).map((item, index) => ({ ...item, best: index === 0 }));
		}
		// split with system memory: smaller is faster
		const decent = usable.filter((item) => (item.variant.bitDepth ?? MIN_BITS) >= MIN_BITS);
		return (decent.length > 0 ? decent : usable)
			.reverse()
			.slice(0, MAX_TILES)
			.map((item) => ({ ...item, best: false }));
	}

	const cards = $derived(
		(suggestionsStore.repos ?? [])
			.map((repo) => ({ repo, tiles: tilesOf(repo) }))
			.filter((card) => card.tiles.length > 0)
			.slice(0, MAX_CARDS)
	);
</script>

<section class="mt-12" aria-labelledby="suggested-heading">
	<h2 id="suggested-heading" class="text-xl">Recommended for this machine</h2>
	<p class="mt-1 mb-4 text-dim">
		Trending on Hugging Face, with the quantizations that suit it. Fit is a first guess from file
		size.
	</p>
	{#if suggestionsStore.failed}
		<p class="text-dim">Could not reach Hugging Face.</p>
	{:else if suggestionsStore.repos === null}
		<p class="text-dim">Looking at trending models...</p>
	{:else if cards.length === 0}
		<p class="text-dim">None of the trending models fit this machine.</p>
	{:else}
		<div class="grid gap-4 xl:grid-cols-2">
			{#each cards as { repo, tiles } (repo.id)}
				<a
					href="#/discover/{repo.id}"
					class="block rounded-xl border border-line bg-panel px-5 py-4 hover:border-accent"
				>
					<h3 class="truncate font-medium">{repo.id}</h3>
					<p class="mt-0.5 text-sm text-dim">
						{[
							repo.parameterCount ? `${formatParams(repo.parameterCount)} parameters` : null,
							repo.contextLength ? `${formatContext(repo.contextLength)} context` : null,
							repo.hasVision ? 'vision' : null
						]
							.filter(Boolean)
							.join(' \u00b7 ')}
					</p>
					<ul class="mt-3 grid grid-cols-2 gap-2 sm:grid-cols-4">
						{#each tiles as tile (tile.variant.key)}
							<li
								class={[
									'rounded-lg border px-3 py-2',
									tile.best ? 'border-accent/60 bg-raised' : 'border-line'
								]}
							>
								<p class="truncate font-mono text-sm">{tile.variant.quant ?? tile.variant.name}</p>
								<p class="text-sm tabular-nums">{formatBytes(tile.variant.sizeBytes)}</p>
								<p class={['text-xs', FIT_TONE[tile.fit]]}>
									{tile.variant.local ? 'On this machine' : FIT_LABEL[tile.fit]}
								</p>
							</li>
						{/each}
					</ul>
				</a>
			{/each}
		</div>
	{/if}
</section>
