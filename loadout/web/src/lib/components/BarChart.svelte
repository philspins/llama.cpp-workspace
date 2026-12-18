<script lang="ts">
	// Horizontal bars for one measure, one bar per row, sharing a zero baseline.
	export interface Bar {
		key: string | number;
		label: string;
		value: number;
		// lines shown on hover and focus
		detail: string[];
	}

	let { title, unit, bars }: { title: string; unit: string; bars: Bar[] } = $props();

	const max = $derived(Math.max(0, ...bars.map((bar) => bar.value)));
	// key of the bar under the pointer or focus
	let active = $state<Bar['key'] | null>(null);

	const format = (value: number) =>
		value >= 100 ? Math.round(value).toLocaleString('en-US') : value.toFixed(1);
</script>

<figure class="rounded-xl border border-line bg-panel px-5 py-4">
	<figcaption class="mb-4">
		<span class="font-medium">{title}</span>
		<span class="ml-2 text-sm text-dim">{unit}</span>
	</figcaption>
	<ul class="flex flex-col gap-3">
		{#each bars as bar (bar.key)}
			<li class="relative">
				<button
					type="button"
					class="block w-full cursor-default rounded text-left outline-offset-4"
					onmouseenter={() => (active = bar.key)}
					onmouseleave={() => (active = null)}
					onfocus={() => (active = bar.key)}
					onblur={() => (active = null)}
				>
					<span class="mb-1 block truncate text-sm text-dim">{bar.label}</span>
					<span class="flex items-center gap-3">
						<span class="block h-3.5 min-w-0 flex-1">
							<span
								class={[
									'block h-full rounded-r bg-series transition-opacity',
									active !== null && active !== bar.key && 'opacity-50'
								]}
								style:width="{max > 0 ? (bar.value / max) * 100 : 0}%"
							></span>
						</span>
						<span class="w-16 shrink-0 text-right text-sm tabular-nums">{format(bar.value)}</span>
					</span>
				</button>
				{#if active === bar.key}
					<div
						class="pointer-events-none absolute top-full left-0 z-10 mt-1 rounded-lg border border-line bg-raised px-3 py-2 text-xs shadow-xl shadow-black/40"
						role="tooltip"
					>
						{#each bar.detail as line (line)}
							<p class="whitespace-nowrap">{line}</p>
						{/each}
					</div>
				{/if}
			</li>
		{/each}
	</ul>
</figure>
