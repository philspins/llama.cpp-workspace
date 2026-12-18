<script lang="ts">
	import { BenchKind, type BenchResult } from '@loadout/shared';
	import Trash2 from '@lucide/svelte/icons/trash-2';
	import { onMount } from 'svelte';
	import BarChart, { type Bar } from '#lib/components/BarChart.svelte';
	import { benchStore } from '#lib/stores/bench.svelte.ts';
	import { enginesStore } from '#lib/stores/engines.svelte.ts';

	// more bars than this stop being comparable at a glance
	const MAX_BARS = 10;
	const ALL = '';

	let modelFilter = $state(ALL);

	onMount(() => {
		void benchStore.load();
	});

	const results = $derived(benchStore.results ?? []);
	const modelNames = $derived([...new Set(results.map((result) => fullName(result)))].sort());
	const shown = $derived(
		modelFilter === ALL ? results : results.filter((result) => fullName(result) === modelFilter)
	);
	const charted = $derived(shown.slice(0, MAX_BARS));

	function fullName(result: BenchResult): string {
		return `${result.modelName}${result.quant ? ` ${result.quant}` : ''}`;
	}

	const KIND_LABEL: Record<BenchKind, string> = {
		[BenchKind.SERVER]: 'server',
		[BenchKind.NATIVE]: 'own tool'
	};

	function paramLabel(result: BenchResult): string {
		const specs = enginesStore.engines.find((engine) => engine.id === result.engine)?.params ?? [];
		return Object.entries(result.params)
			.filter(([, value]) => value !== null)
			.map(([key, value]) => `${specs.find((spec) => spec.key === key)?.label ?? key} ${value}`)
			.join(', ');
	}

	const engineLabel = (result: BenchResult) =>
		`${result.engine} ${result.engineVersion}${result.engineVariant ? ` ${result.engineVariant}` : ''}`;

	function toBars(value: (result: BenchResult) => number): Bar[] {
		return charted.map((result) => ({
			key: result.id,
			label: `#${result.id} ${modelFilter === ALL ? `${fullName(result)}, ` : ''}${engineLabel(result)}, ${KIND_LABEL[result.kind]}`,
			value: value(result),
			detail: [
				`#${result.id} ${fullName(result)}`,
				`${engineLabel(result)} (${KIND_LABEL[result.kind]})`,
				paramLabel(result) || 'Engine defaults',
				`${result.promptTokens} prompt tokens, ${result.genTokens} answer tokens, ${result.repetitions} runs`
			]
		}));
	}

	const number = (value: number) =>
		value >= 100 ? Math.round(value).toLocaleString('en-US') : value.toFixed(1);
	const seconds = (ms: number | null) => (ms === null ? '' : `${(ms / 1000).toFixed(2)} s`);
	const when = (iso: string) =>
		new Date(iso).toLocaleString('en-CA', {
			dateStyle: 'short',
			timeStyle: 'short',
			hour12: false
		});
</script>

<h1 class="mb-2 text-4xl">Benchmarks</h1>
<p class="mb-6 text-dim">
	Measured on this machine. Start one from the <a class="text-accent hover:underline" href="#/run"
		>Run</a
	> page.
</p>

{#if benchStore.error}
	<p class="mb-6 text-bad" role="alert">{benchStore.error}</p>
{/if}

{#if benchStore.results === null}
	<p class="text-dim">Loading results...</p>
{:else if results.length === 0}
	<p class="rounded-xl border border-dashed border-line px-6 py-8 text-dim">
		No benchmark results yet.
	</p>
{:else}
	<label class="mb-5 flex items-center gap-3">
		<span class="text-dim">Model</span>
		<select
			class="rounded-lg border border-line bg-panel px-3 py-2 text-ink"
			bind:value={modelFilter}
		>
			<option value={ALL}>All models</option>
			{#each modelNames as name (name)}
				<option value={name}>{name}</option>
			{/each}
		</select>
	</label>

	<div class="mb-2 grid gap-5 lg:grid-cols-2">
		<BarChart title="Generation speed" unit="tokens per second" bars={toBars((r) => r.genTps)} />
		<BarChart
			title="Prompt reading speed"
			unit="tokens per second"
			bars={toBars((r) => r.promptTps)}
		/>
	</div>
	{#if shown.length > MAX_BARS}
		<p class="mb-2 text-sm text-dim">
			The charts show the newest {MAX_BARS} of {shown.length} results. The table has all of them.
		</p>
	{/if}

	<div class="mt-6 overflow-x-auto rounded-xl border border-line bg-panel">
		<table class="w-full text-sm">
			<thead class="text-left text-faint">
				<tr>
					<th class="px-5 py-3 font-normal">#</th>
					<th class="px-3 py-3 font-normal">When</th>
					<th class="px-3 py-3 font-normal">Model</th>
					<th class="px-3 py-3 font-normal">Engine</th>
					<th class="px-3 py-3 font-normal">Parameters</th>
					<th class="px-3 py-3 text-right font-normal">Generation</th>
					<th class="px-3 py-3 text-right font-normal">Prompt</th>
					<th class="px-3 py-3 text-right font-normal">First token</th>
					<th class="px-3 py-3 text-right font-normal">Load</th>
					<th class="px-5 py-3"><span class="sr-only">Actions</span></th>
				</tr>
			</thead>
			<tbody>
				{#each shown as result (result.id)}
					<tr class="border-t border-line/60 align-top">
						<td class="px-5 py-3 text-dim tabular-nums">{result.id}</td>
						<td class="px-3 py-3 whitespace-nowrap text-dim">{when(result.createdAt)}</td>
						<td class="px-3 py-3">{fullName(result)}</td>
						<td class="px-3 py-3 whitespace-nowrap">
							{engineLabel(result)}
							<span class="text-dim">({KIND_LABEL[result.kind]})</span>
						</td>
						<td class="max-w-xs px-3 py-3 text-dim">
							{paramLabel(result) || 'Engine defaults'}
							{#if result.extraArgs}<span class="font-mono text-xs">{result.extraArgs}</span>{/if}
						</td>
						<td class="px-3 py-3 text-right font-medium whitespace-nowrap tabular-nums">
							{number(result.genTps)} <span class="font-normal text-dim">tok/s</span>
						</td>
						<td class="px-3 py-3 text-right whitespace-nowrap tabular-nums">
							{number(result.promptTps)} <span class="text-dim">tok/s</span>
						</td>
						<td class="px-3 py-3 text-right whitespace-nowrap tabular-nums"
							>{seconds(result.ttftMs)}</td
						>
						<td class="px-3 py-3 text-right whitespace-nowrap tabular-nums"
							>{seconds(result.loadMs)}</td
						>
						<td class="px-5 py-3 text-right">
							<button
								type="button"
								class="rounded p-1.5 text-faint hover:text-bad"
								aria-label="Delete result {result.id}"
								onclick={() => benchStore.remove(result.id)}
							>
								<Trash2 class="size-4" aria-hidden="true" />
							</button>
						</td>
					</tr>
				{/each}
			</tbody>
		</table>
	</div>
{/if}
