<script lang="ts">
	import { type HfModelSummary, HfSort } from '@loadout/shared';
	import TagList from '#lib/components/TagList.svelte';
	import Eye from '@lucide/svelte/icons/eye';
	import Lock from '@lucide/svelte/icons/lock';
	import Search from '@lucide/svelte/icons/search';
	import { untrack } from 'svelte';
	import { page } from '$app/state';
	import { api } from '#lib/services/api.ts';
	import { formatAge, formatContext, formatCount, formatParams } from '#lib/utils/format.ts';

	const SORTS: { value: HfSort; label: string }[] = [
		{ value: HfSort.TRENDING, label: 'Trending' },
		{ value: HfSort.DOWNLOADS, label: 'Most downloaded' },
		{ value: HfSort.LIKES, label: 'Most liked' },
		{ value: HfSort.MODIFIED, label: 'Recently updated' },
		{ value: HfSort.CREATED, label: 'Newest' }
	];

	let query = $state('');
	let sort = $state<HfSort>(HfSort.TRENDING);
	let results = $state<HfModelSummary[] | null>(null);
	let error = $state<string | null>(null);
	let loading = $state(false);
	// only the answer to the latest request may show
	let latest = 0;

	// the tag filters live in the address, so chips on other pages can set them
	const tags = $derived(
		new URLSearchParams(page.url.hash.split('?')[1] ?? '')
			.get('tags')
			?.split(',')
			.filter(Boolean)
			.slice(0, 5) ?? []
	);

	async function search() {
		const ticket = ++latest;
		loading = true;
		try {
			const found = await api.hfSearch(query, sort, tags);
			if (ticket !== latest) return;
			results = found;
			error = null;
		} catch (cause) {
			if (ticket !== latest) return;
			error = cause instanceof Error ? cause.message : String(cause);
		} finally {
			if (ticket === latest) loading = false;
		}
	}

	// runs on load and whenever the tag filters change
	$effect(() => {
		void tags;
		// the search text and sort order only apply on submit
		untrack(() => void search());
	});

	const control =
		'rounded-lg border border-line bg-panel px-3 py-2.5 text-ink placeholder:text-faint';
</script>

<h1 class="mb-2 text-4xl">Discover</h1>
<p class="mb-6 text-dim">GGUF models on Hugging Face.</p>

<form
	class="mb-6 flex gap-3"
	role="search"
	onsubmit={(event) => {
		event.preventDefault();
		void search();
	}}
>
	<label class="relative flex-1">
		<span class="sr-only">Search models</span>
		<Search class="absolute top-3 left-3 size-5 text-faint" aria-hidden="true" />
		<input
			class="{control} w-full pl-10"
			type="search"
			placeholder="Search models"
			bind:value={query}
		/>
	</label>
	<label>
		<span class="sr-only">Sort by</span>
		<select class={control} bind:value={sort} onchange={search}>
			{#each SORTS as option (option.value)}
				<option value={option.value}>{option.label}</option>
			{/each}
		</select>
	</label>
	<button type="submit" class="rounded-lg bg-accent px-5 font-medium text-accent-ink">Search</button
	>
</form>

{#if tags.length > 0}
	<div class="mb-4 flex flex-wrap items-center gap-2 text-sm text-dim">
		<span>Filtered by</span>
		<TagList {tags} active={tags} />
		<a href="#/discover" class="text-accent hover:underline">Clear</a>
	</div>
{/if}

{#if error}
	<p class="text-bad" role="alert">{error}</p>
{:else if results === null}
	<p class="text-dim">Loading models...</p>
{:else if results.length === 0}
	<p class="text-dim">No GGUF models match.</p>
{:else}
	<div class={['overflow-x-auto rounded-xl border border-line bg-panel', loading && 'opacity-60']}>
		<table class="w-full text-sm">
			<thead class="text-left text-faint">
				<tr>
					<th class="px-5 py-3 font-normal">Model</th>
					<th class="px-3 py-3 text-right font-normal">Params</th>
					<th class="px-3 py-3 text-right font-normal">Context</th>
					<th class="px-3 py-3 font-normal">Quants</th>
					<th class="px-3 py-3 text-right font-normal">Downloads</th>
					<th class="px-5 py-3 text-right font-normal">Updated</th>
				</tr>
			</thead>
			<tbody>
				{#each results as model (model.id)}
					{@const [owner, name] = model.id.split('/')}
					<tr class="border-t border-line/60 hover:bg-raised">
						<td class="max-w-md px-5 py-3">
							<a href="#/discover/{owner}/{name}" class="flex items-center gap-2 hover:text-accent">
								<span class="truncate">
									<span class="text-dim">{owner}/</span><span class="font-medium">{name}</span>
								</span>
								{#if model.hasVision}
									<Eye class="size-4 shrink-0 text-dim" aria-label="Has a vision projector" />
								{/if}
								{#if model.gated}
									<Lock class="size-4 shrink-0 text-warn" aria-label="Gated: needs a token" />
								{/if}
							</a>
							<div class="mt-1.5"><TagList tags={model.tags} max={4} active={tags} /></div>
						</td>
						<td class="px-3 py-3 text-right tabular-nums">
							{model.parameterCount ? formatParams(model.parameterCount) : ''}
						</td>
						<td class="px-3 py-3 text-right tabular-nums">
							{model.contextLength ? formatContext(model.contextLength) : ''}
						</td>
						<td class="px-3 py-3 whitespace-nowrap text-dim">
							{#if model.quants.length > 0}
								<span class="text-ink tabular-nums">{model.quants.length}</span>
								{#if model.minBits !== null}
									&middot; {model.minBits === model.maxBits
										? `${model.minBits}-bit`
										: `${model.minBits} to ${model.maxBits}-bit`}
								{/if}
							{/if}
						</td>
						<td class="px-3 py-3 text-right tabular-nums">{formatCount(model.downloads)}</td>
						<td class="px-5 py-3 text-right whitespace-nowrap text-dim">
							{model.lastModified ? formatAge(model.lastModified) : ''}
						</td>
					</tr>
				{/each}
			</tbody>
		</table>
	</div>
{/if}
