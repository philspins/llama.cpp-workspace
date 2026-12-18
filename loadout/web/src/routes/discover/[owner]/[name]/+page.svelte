<script lang="ts">
	import {
		AddonKind,
		DownloadStatus,
		FitLevel,
		fitOf,
		type HfFile,
		type HfRepo,
		ModelFileRole,
		pickBestVariant
	} from '@loadout/shared';
	import ArrowLeft from '@lucide/svelte/icons/arrow-left';
	import Check from '@lucide/svelte/icons/check';
	import Download from '@lucide/svelte/icons/download';
	import TagList from '#lib/components/TagList.svelte';
	import ExternalLink from '@lucide/svelte/icons/external-link';
	import { page } from '$app/state';
	import { api } from '#lib/services/api.ts';
	import { downloadsStore } from '#lib/stores/downloads.svelte.ts';
	import { hardwareStore } from '#lib/stores/hardware.svelte.ts';
	import { FIT_LABEL, FIT_TONE } from '#lib/utils/fit.ts';
	import { formatBytes, formatContext, formatCount, formatParams } from '#lib/utils/format.ts';

	const repoId = $derived(`${page.params.owner}/${page.params.name}`);

	let repo = $state<HfRepo | null>(null);
	let error = $state<string | null>(null);

	$effect(() => {
		const id = repoId;
		repo = null;
		error = null;
		api.hfRepo(id).then(
			(loaded) => {
				if (id === repoId) repo = loaded;
			},
			(cause: Error) => {
				if (id === repoId) error = cause.message;
			}
		);
	});

	type FileState = 'local' | 'busy' | 'none';

	// The file list says what was on disk when it loaded; downloads since then count too.
	function stateOf(files: HfFile[]): FileState {
		let busy = false;
		let missing = false;
		for (const file of files) {
			const download = downloadsStore.find(repoId, file.path);
			if (file.local || download?.status === DownloadStatus.DONE) continue;
			if (download && download.status !== DownloadStatus.ERROR) busy = true;
			else missing = true;
		}
		return busy ? 'busy' : missing ? 'none' : 'local';
	}

	function start(files: HfFile[]) {
		void downloadsStore.start(
			repoId,
			files.filter((file) => !file.local).map((file) => file.path)
		);
	}

	const FIT_CLASS: Record<FitLevel, string> = {
		[FitLevel.GPU]: 'text-good',
		[FitLevel.SPLIT]: 'text-warn',
		[FitLevel.NONE]: 'text-bad'
	};

	const ADDON_TEXT: Record<AddonKind, { label: string; help: string }> = {
		[AddonKind.ADAPTER]: {
			label: 'LoRA adapter',
			help: 'Weight edits applied on top of a model. A build that already has them merged in does not need it, and loading both applies the edit twice.'
		},
		[AddonKind.DRAFT]: {
			label: 'Draft model',
			help: 'Speeds up generation by guessing tokens ahead for the main model to check. The answers stay the same.'
		}
	};
	const models = $derived((repo?.variants ?? []).filter((variant) => variant.addon === null));
	const addons = $derived((repo?.variants ?? []).filter((variant) => variant.addon !== null));

	const best = $derived(
		hardwareStore.info ? pickBestVariant(repo?.variants ?? [], hardwareStore.info) : null
	);
	const BEST_REASON: Record<FitLevel, string> = {
		[FitLevel.GPU]: 'Fits on the GPU. It is the largest build that does.',
		[FitLevel.SPLIT]:
			'Nothing fits on the GPU alone, so this runs split with system memory. It is the smallest build of 3 bits or more, since smaller is faster.',
		[FitLevel.NONE]: 'Nothing in this repo fits this machine. This is the smallest build.'
	};

	const sidecarGroups = $derived(
		[
			{ role: ModelFileRole.MMPROJ, label: 'Vision projectors' },
			{ role: ModelFileRole.ENGRAM, label: 'Lookup tables' }
		]
			.map((group) => ({
				...group,
				items: (repo?.sidecars ?? []).filter((sidecar) => sidecar.role === group.role)
			}))
			.filter((group) => group.items.length > 0)
	);
</script>

{#snippet action(files: HfFile[], sizeBytes: number)}
	{@const state = stateOf(files)}
	{#if state === 'local'}
		<span class="inline-flex items-center gap-1.5 text-good">
			<Check class="size-4" aria-hidden="true" />
			On disk
		</span>
	{:else if state === 'busy'}
		<span class="text-dim">Downloading...</span>
	{:else}
		<button
			type="button"
			class="inline-flex items-center gap-2 rounded-lg bg-accent px-3 py-1.5 font-medium text-accent-ink"
			aria-label="Download {files[0].path}, {formatBytes(sizeBytes)}"
			onclick={() => start(files)}
		>
			<Download class="size-4" aria-hidden="true" />
			{formatBytes(sizeBytes)}
		</button>
	{/if}
{/snippet}

<a href="#/discover" class="mb-5 inline-flex items-center gap-2 text-dim hover:text-ink">
	<ArrowLeft class="size-4" aria-hidden="true" />
	Discover
</a>

<h1 class="mb-3 text-3xl break-all">
	<span class="text-dim">{page.params.owner}/</span>{page.params.name}
</h1>

{#if error}
	<p class="text-bad" role="alert">{error}</p>
{:else if !repo}
	<p class="text-dim">Loading the file list...</p>
{:else}
	<p class="mb-4 flex flex-wrap items-center gap-x-5 gap-y-1 text-dim">
		{#if repo.parameterCount}<span>{formatParams(repo.parameterCount)} parameters</span>{/if}
		{#if repo.contextLength}<span>{formatContext(repo.contextLength)} context</span>{/if}
		{#if repo.license}<span>{repo.license}</span>{/if}
		<span>{formatCount(repo.downloads)} downloads</span>
		{#if repo.gated}<span class="text-warn">Gated: needs a token</span>{/if}
		<a
			href="https://huggingface.co/{repo.id}"
			target="_blank"
			rel="noreferrer"
			class="inline-flex items-center gap-1.5 text-accent hover:underline"
		>
			Hugging Face
			<ExternalLink class="size-3.5" aria-hidden="true" />
		</a>
	</p>
	<div class="mb-8"><TagList tags={repo.tags} /></div>

	{#if best}
		<div
			class="mb-6 flex flex-wrap items-center justify-between gap-x-6 gap-y-3 rounded-xl border border-line bg-panel px-5 py-4"
		>
			<div class="min-w-0">
				<p class="text-sm text-dim">
					{best.fit === FitLevel.NONE ? 'Closest to fitting' : 'Best for this machine'}
				</p>
				<p class="mt-0.5">
					<span class="font-mono break-all">{best.variant.quant ?? best.variant.name}</span>
					<span class={['ml-2 text-sm', FIT_TONE[best.fit]]}>{FIT_LABEL[best.fit]}</span>
				</p>
				<p class="mt-1 text-sm text-dim">{BEST_REASON[best.fit]}</p>
			</div>
			<span class="shrink-0">{@render action(best.variant.files, best.variant.sizeBytes)}</span>
		</div>
	{/if}

	<h2 class="mb-3 text-xl">Quantizations</h2>
	{#if models.length === 0}
		<p class="text-dim">This repo has no GGUF model files.</p>
	{:else}
		<div class="overflow-x-auto rounded-xl border border-line bg-panel">
			<table class="w-full text-sm">
				<thead class="text-left text-faint">
					<tr>
						<th class="px-5 py-3 font-normal">Quant</th>
						<th class="px-3 py-3 font-normal">Bits</th>
						<th class="px-3 py-3 text-right font-normal">Size</th>
						<th class="px-3 py-3 font-normal">
							<span title="A first guess from file size. It ignores context size and engine.">
								Fit on this machine
							</span>
						</th>
						<th class="px-5 py-3 text-right font-normal"><span class="sr-only">Download</span></th>
					</tr>
				</thead>
				<tbody>
					{#each models as variant (variant.key)}
						{@const fit = hardwareStore.info ? fitOf(variant.sizeBytes, hardwareStore.info) : null}
						<tr class="border-t border-line/60">
							<td class="px-5 py-3">
								<span class="font-mono">{variant.quant ?? variant.name}</span>
								{#if best && best.fit !== FitLevel.NONE && best.variant.key === variant.key}
									<span class="ml-2 rounded-full bg-raised px-2 py-0.5 text-xs text-accent"
										>Best</span
									>
								{/if}
								{#if variant.files.length > 1}
									<span class="ml-2 text-faint">{variant.files.length} parts</span>
								{/if}
							</td>
							<td class="px-3 py-3 text-dim">{variant.bitDepth ? `${variant.bitDepth}-bit` : ''}</td
							>
							<td class="px-3 py-3 text-right tabular-nums">{formatBytes(variant.sizeBytes)}</td>
							<td class="px-3 py-3">
								{#if fit}<span class={FIT_CLASS[fit]}>{FIT_LABEL[fit]}</span>{/if}
							</td>
							<td class="px-5 py-3 text-right whitespace-nowrap">
								{@render action(variant.files, variant.sizeBytes)}
							</td>
						</tr>
					{/each}
				</tbody>
			</table>
		</div>
	{/if}

	{#if addons.length > 0}
		<h2 class="mt-8 mb-1 text-xl">Add-ons</h2>
		<p class="mb-3 text-sm text-dim">
			Optional files that go with a model. They do not run on their own.
		</p>
		<ul class="rounded-xl border border-line bg-panel text-sm">
			{#each addons as variant (variant.key)}
				{@const text = ADDON_TEXT[variant.addon as AddonKind]}
				<li
					class="flex items-center justify-between gap-4 border-b border-line/60 px-5 py-3 last:border-b-0"
				>
					<div class="min-w-0">
						<p>
							<span class="font-mono break-all">{variant.quant ?? variant.name}</span>
							<span class="ml-2 rounded-full bg-raised px-2 py-0.5 text-xs text-dim"
								>{text.label}</span
							>
						</p>
						<p class="mt-1 text-dim">{text.help}</p>
					</div>
					<span class="shrink-0">{@render action(variant.files, variant.sizeBytes)}</span>
				</li>
			{/each}
		</ul>
	{/if}

	{#each sidecarGroups as group (group.role)}
		<h2 class="mt-8 mb-3 text-xl">{group.label}</h2>
		<ul class="rounded-xl border border-line bg-panel text-sm">
			{#each group.items as sidecar (sidecar.file.path)}
				<li
					class="flex items-center justify-between gap-4 border-b border-line/60 px-5 py-3 last:border-b-0"
				>
					<span class="font-mono break-all">{sidecar.file.path}</span>
					<span class="shrink-0">{@render action([sidecar.file], sidecar.file.sizeBytes)}</span>
				</li>
			{/each}
		</ul>
	{/each}
{/if}
