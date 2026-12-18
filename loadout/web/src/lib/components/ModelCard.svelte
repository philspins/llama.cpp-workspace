<script lang="ts">
	import { type LocalModel, type ModelFile, ModelFileRole, ModelSource } from '@loadout/shared';
	import ChevronDown from '@lucide/svelte/icons/chevron-down';
	import Play from '@lucide/svelte/icons/play';
	import Trash2 from '@lucide/svelte/icons/trash-2';
	import TriangleAlert from '@lucide/svelte/icons/triangle-alert';
	import { libraryStore } from '#lib/stores/library.svelte.ts';
	import { runStore } from '#lib/stores/run.svelte.ts';
	import { formatBytes, formatContext } from '#lib/utils/format.ts';
	import ConfirmDialog from './ConfirmDialog.svelte';

	let { model }: { model: LocalModel } = $props();

	let expanded = $state(false);
	let pendingDelete = $state<ModelFile[] | null>(null);
	let confirmOpen = $state(false);

	const ROLE_LABEL: Record<ModelFileRole, string> = {
		[ModelFileRole.WEIGHTS]: 'Weights',
		[ModelFileRole.MMPROJ]: 'Vision projector',
		[ModelFileRole.ENGRAM]: 'Lookup table'
	};

	const facts = $derived(
		[
			model.metadata?.sizeLabel,
			model.metadata?.architecture,
			model.metadata?.contextLength
				? `${formatContext(model.metadata.contextLength)} context`
				: null,
			model.repo ?? (model.source === ModelSource.HF_CACHE ? 'Hugging Face cache' : null)
		].filter(Boolean)
	);

	function askDelete(files: ModelFile[]) {
		pendingDelete = files;
		confirmOpen = true;
	}

	const pendingBytes = $derived(
		(pendingDelete ?? []).reduce((sum, file) => sum + file.sizeBytes, 0)
	);
</script>

<article class="rounded-xl border border-line bg-panel">
	<button
		type="button"
		class="flex w-full items-center gap-5 px-6 py-5 text-left"
		aria-expanded={expanded}
		onclick={() => (expanded = !expanded)}
	>
		<div class="min-w-0 flex-1">
			<h3 class="flex items-center gap-3 text-lg font-medium">
				<span class="truncate">{model.name}</span>
				{#if !model.complete}
					<span class="flex shrink-0 items-center gap-1.5 text-sm font-normal text-warn">
						<TriangleAlert class="size-4" aria-hidden="true" />
						Missing parts
					</span>
				{/if}
			</h3>
			<p class="mt-1 truncate text-dim">
				{#if model.bitDepth}<span class="text-ink">{model.bitDepth}-bit</span> &middot;{/if}
				{[model.quant ?? 'Unknown quant', ...facts].join(' \u00b7 ')}
			</p>
		</div>
		<div class="shrink-0 text-right">
			<p class="text-xl font-medium">{formatBytes(model.sizeBytes)}</p>
			<p class="text-sm text-dim">on disk</p>
		</div>
		<ChevronDown
			class={['size-5 shrink-0 text-faint transition-transform', expanded && 'rotate-180']}
			aria-hidden="true"
		/>
	</button>

	{#if expanded}
		<div class="border-t border-line px-6 py-5">
			<table class="w-full text-sm">
				<thead class="text-left text-faint">
					<tr>
						<th class="pb-2 font-normal">File</th>
						<th class="pb-2 font-normal">Kind</th>
						<th class="pb-2 text-right font-normal">Size</th>
						<th class="pb-2"><span class="sr-only">Actions</span></th>
					</tr>
				</thead>
				<tbody>
					{#each [...model.files, ...model.sidecars] as file (file.path)}
						<tr class="border-t border-line/60">
							<td class="py-2 pr-4 font-mono break-all" title={file.path}>{file.name}</td>
							<td class="py-2 pr-4 whitespace-nowrap text-dim">{ROLE_LABEL[file.role]}</td>
							<td class="py-2 text-right whitespace-nowrap tabular-nums">
								{formatBytes(file.sizeBytes)}
							</td>
							<td class="w-10 py-2 text-right">
								{#if file.role !== ModelFileRole.WEIGHTS}
									<button
										type="button"
										class="rounded p-1.5 text-faint hover:text-bad"
										aria-label="Delete {file.name}"
										onclick={() => askDelete([file])}
									>
										<Trash2 class="size-4" aria-hidden="true" />
									</button>
								{/if}
							</td>
						</tr>
					{/each}
				</tbody>
			</table>
			<div class="mt-4 flex items-center justify-between gap-4">
				<p class="truncate font-mono text-sm text-faint" title={model.dir}>{model.dir}</p>
				<div class="flex shrink-0 gap-3">
					<button
						type="button"
						class="flex shrink-0 items-center gap-2 rounded-lg border border-line px-4 py-2 text-dim hover:border-bad hover:text-bad"
						onclick={() => askDelete(model.files)}
					>
						<Trash2 class="size-4" aria-hidden="true" />
						Delete model
					</button>
					<a
						href="#/models/{model.id}"
						class="flex items-center rounded-lg border border-line px-4 py-2 text-dim hover:border-accent hover:text-accent"
					>
						Details and settings
					</a>
					<a
						href="#/run"
						class="flex items-center gap-2 rounded-lg bg-accent px-4 py-2 font-medium text-accent-ink"
						onclick={() => (runStore.draftModelId = model.id)}
					>
						<Play class="size-4" aria-hidden="true" />
						Launch
					</a>
				</div>
			</div>
		</div>
	{/if}
</article>

<ConfirmDialog
	bind:open={confirmOpen}
	title="Delete {pendingDelete?.length === 1 ? 'this file' : 'these files'}?"
	confirmLabel="Delete {formatBytes(pendingBytes)}"
	onconfirm={() => libraryStore.deleteFiles((pendingDelete ?? []).map((file) => file.path))}
>
	<p class="mb-3">This removes the files from disk. It cannot be undone.</p>
	<ul class="flex flex-col gap-1 font-mono text-sm break-all text-ink">
		{#each pendingDelete ?? [] as file (file.path)}
			<li>{file.path}</li>
		{/each}
	</ul>
</ConfirmDialog>
