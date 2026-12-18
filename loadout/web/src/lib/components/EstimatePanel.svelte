<script lang="ts">
	import {
		type EngineId,
		estimateMemory,
		estimateSpeed,
		FitLevel,
		type LocalModel,
		type ModelFile,
		type ParamValues,
		SpeedBasis
	} from '@loadout/shared';
	import { benchStore } from '#lib/stores/bench.svelte.ts';
	import { hardwareStore } from '#lib/stores/hardware.svelte.ts';
	import { libraryStore } from '#lib/stores/library.svelte.ts';
	import { FIT_TONE } from '#lib/utils/fit.ts';
	import { formatBytes, formatContext } from '#lib/utils/format.ts';

	// What a model would need and how fast it would be with these launch parameters.
	let {
		model,
		engine,
		params,
		sidecars = []
	}: {
		model: LocalModel;
		engine: EngineId;
		params: ParamValues;
		sidecars?: ModelFile[];
	} = $props();

	const memory = $derived(
		hardwareStore.info ? estimateMemory(model, params, hardwareStore.info, sidecars) : null
	);
	const speed = $derived(
		estimateSpeed(
			model,
			engine,
			params,
			benchStore.results ?? [],
			libraryStore.library?.models ?? []
		)
	);

	const FIT_TEXT: Record<FitLevel, string> = {
		[FitLevel.GPU]: 'Fits on the GPU',
		[FitLevel.SPLIT]: 'Fits, split between GPU and system memory',
		[FitLevel.NONE]: 'Does not fit with these settings'
	};
	const BASIS_TEXT: Record<SpeedBasis, string> = {
		[SpeedBasis.MEASURED]: 'measured with these settings',
		[SpeedBasis.OTHER_SETTINGS]: 'measured with other settings',
		[SpeedBasis.SCALED]: 'estimated from another model on this machine'
	};

	const rate = (value: number) =>
		value >= 100 ? Math.round(value).toLocaleString('en-US') : value.toFixed(1);
</script>

{#snippet meter(label: string, used: number, capacity: number)}
	{@const over = used > capacity}
	<div>
		<div class="mb-1.5 flex items-baseline justify-between gap-3 text-sm">
			<span class="text-dim">{label}</span>
			<span class="tabular-nums">
				{formatBytes(used)}
				<span class="text-dim">of {formatBytes(capacity)} usable</span>
				{#if over}<span class="ml-1 font-medium text-bad">too much</span>{/if}
			</span>
		</div>
		<div class="h-2 overflow-hidden rounded-full bg-raised">
			<div
				class={['h-full rounded-full', over ? 'bg-bad' : 'bg-series']}
				style:width="{capacity > 0 ? Math.min(used / capacity, 1) * 100 : 0}%"
			></div>
		</div>
	</div>
{/snippet}

{#if memory}
	<div class="rounded-xl border border-line bg-panel px-5 py-4">
		<div class="mb-4 flex flex-wrap items-baseline justify-between gap-x-6 gap-y-1">
			<p class={['font-medium', FIT_TONE[memory.fit]]}>{FIT_TEXT[memory.fit]}</p>
			<p class="text-sm text-dim">
				Estimate for {formatContext(memory.context)} context: {formatBytes(memory.weightsBytes)} weights,
				{formatBytes(memory.contextBytes)} context cache, {formatBytes(memory.overheadBytes)} working
				memory{#if memory.diskBytes > 0}, {formatBytes(memory.diskBytes)} read from disk as needed{/if}
			</p>
		</div>
		<div class="grid gap-x-8 gap-y-4 md:grid-cols-2">
			{#if memory.capacity.sharedMemory}
				{@render meter(
					'System memory (shared with the GPU)',
					memory.gpuBytes + memory.ramBytes,
					memory.capacity.ramBytes
				)}
			{:else}
				{@render meter('GPU memory', memory.gpuBytes, memory.capacity.gpuBytes)}
				{@render meter('System memory', memory.ramBytes, memory.capacity.ramBytes)}
			{/if}
		</div>
		<p class="mt-4 text-sm">
			{#if speed}
				<span class="font-medium tabular-nums">
					{speed.basis === SpeedBasis.MEASURED ? '' : 'About '}{rate(speed.genTps)} tok/s
				</span>
				generation,
				<span class="tabular-nums">{rate(speed.promptTps)} tok/s</span> prompt reading
				<span class="text-dim">
					({BASIS_TEXT[speed.basis]},
					<a class="hover:underline" href="#/benchmarks">result #{speed.resultId}</a>)
				</span>
			{:else}
				<span class="text-dim">No speed estimate yet: run a benchmark to get one.</span>
			{/if}
		</p>
	</div>
{/if}
