<script lang="ts">
	import { type Download, DownloadStatus, JobStatus } from '@loadout/shared';
	import Check from '@lucide/svelte/icons/check';
	import ChevronDown from '@lucide/svelte/icons/chevron-down';
	import ChevronUp from '@lucide/svelte/icons/chevron-up';
	import Pause from '@lucide/svelte/icons/pause';
	import Play from '@lucide/svelte/icons/play';
	import X from '@lucide/svelte/icons/x';
	import { api } from '#lib/services/api.ts';
	import { downloadsStore } from '#lib/stores/downloads.svelte.ts';
	import { enginesStore } from '#lib/stores/engines.svelte.ts';
	import { formatBytes, formatDuration } from '#lib/utils/format.ts';

	const items = $derived([...downloadsStore.items.values()]);
	const jobs = $derived([...enginesStore.jobs.values()]);

	// closed until something runs, so it does not cover the page
	let open = $state(false);
	const DOWNLOAD_ACTIVE: DownloadStatus[] = [
		DownloadStatus.QUEUED,
		DownloadStatus.DOWNLOADING,
		DownloadStatus.VERIFYING
	];
	const activeCount = $derived(
		jobs.filter((job) => job.status === JobStatus.RUNNING).length +
			items.filter((item) => DOWNLOAD_ACTIVE.includes(item.status)).length
	);

	$effect(() => {
		if (activeCount > 0) open = true;
	});

	const ignore = () => {
		// the job list shows the outcome
	};

	const fileName = (download: Download) => download.path.slice(download.path.lastIndexOf('/') + 1);

	function statusText(download: Download): string {
		switch (download.status) {
			case DownloadStatus.QUEUED:
				return 'Waiting';
			case DownloadStatus.PAUSED:
				return 'Paused';
			case DownloadStatus.VERIFYING:
				return 'Checking the file';
			case DownloadStatus.DONE:
				return 'Done';
			case DownloadStatus.ERROR:
				return download.error ?? 'Failed';
			default: {
				if (download.bytesPerSecond <= 0) return 'Starting';
				const left = (download.totalBytes - download.receivedBytes) / download.bytesPerSecond;
				return `${formatBytes(download.bytesPerSecond)}/s, ${formatDuration(left)} left`;
			}
		}
	}

	const iconButton = 'rounded p-1.5 text-dim hover:bg-raised hover:text-ink';
</script>

{#if items.length > 0 || jobs.length > 0}
	<section
		class="fixed right-6 bottom-6 z-10 w-96 rounded-xl border border-line bg-panel shadow-2xl shadow-black/50"
		aria-label="Activity"
	>
		<h2 class="font-sans text-sm font-medium">
			<button
				type="button"
				class="flex w-full items-center gap-2 px-4 py-3 text-left"
				aria-expanded={open}
				onclick={() => (open = !open)}
			>
				<span class="flex-1">Activity</span>
				{#if activeCount > 0}
					<span class="font-normal text-dim">{activeCount} running</span>
				{/if}
				{#if open}
					<ChevronDown class="size-4 text-dim" aria-hidden="true" />
				{:else}
					<ChevronUp class="size-4 text-dim" aria-hidden="true" />
				{/if}
			</button>
		</h2>
		<ul class={['max-h-80 overflow-y-auto border-t border-line', !open && 'hidden']}>
			{#each jobs as job (job.id)}
				{@const running = job.status === JobStatus.RUNNING}
				<li class="border-b border-line/60 px-4 py-3 last:border-b-0">
					<div class="flex items-center gap-2">
						<p class="min-w-0 flex-1 truncate text-sm">{job.title}</p>
						{#if !running || job.cancelable}
							<button
								type="button"
								class={iconButton}
								aria-label="{running ? 'Cancel' : 'Clear'} {job.title}"
								onclick={() =>
									(running ? api.cancelJob(job.id) : api.dismissJob(job.id)).catch(ignore)}
							>
								<X class="size-4" aria-hidden="true" />
							</button>
						{/if}
					</div>
					{#if running}
						<div class="mt-2 h-1.5 overflow-hidden rounded-full bg-raised">
							<div
								class={['h-full rounded-full bg-accent', job.progress === null && 'animate-pulse']}
								style:width="{(job.progress ?? 1) * 100}%"
							></div>
						</div>
					{/if}
					<p
						class={[
							'mt-1.5 flex items-center gap-1 text-xs',
							job.status === JobStatus.ERROR ? 'text-bad' : 'text-dim'
						]}
					>
						{#if job.status === JobStatus.DONE}<Check
								class="size-3.5 text-good"
								aria-hidden="true"
							/>{/if}
						{job.status === JobStatus.ERROR ? job.error : job.message}
					</p>
				</li>
			{/each}
			{#each items as download (download.id)}
				{@const percent =
					download.totalBytes > 0 ? (download.receivedBytes / download.totalBytes) * 100 : 0}
				{@const done = download.status === DownloadStatus.DONE}
				{@const failed = download.status === DownloadStatus.ERROR}
				<li class="border-b border-line/60 px-4 py-3 last:border-b-0">
					<div class="flex items-center gap-2">
						<p class="min-w-0 flex-1 truncate font-mono text-sm" title={download.dest}>
							{fileName(download)}
						</p>
						{#if download.status === DownloadStatus.DOWNLOADING || download.status === DownloadStatus.QUEUED}
							<button
								type="button"
								class={iconButton}
								aria-label="Pause {fileName(download)}"
								onclick={() => downloadsStore.pause(download.id)}
							>
								<Pause class="size-4" aria-hidden="true" />
							</button>
						{:else if download.status === DownloadStatus.PAUSED || failed}
							<button
								type="button"
								class={iconButton}
								aria-label="Resume {fileName(download)}"
								onclick={() => downloadsStore.resume(download.id)}
							>
								<Play class="size-4" aria-hidden="true" />
							</button>
						{/if}
						<button
							type="button"
							class={iconButton}
							aria-label="{done ? 'Clear' : 'Cancel'} {fileName(download)}"
							onclick={() => downloadsStore.remove(download.id)}
						>
							<X class="size-4" aria-hidden="true" />
						</button>
					</div>
					{#if !done}
						<div
							class="mt-2 h-1.5 overflow-hidden rounded-full bg-raised"
							role="progressbar"
							aria-valuenow={Math.round(percent)}
							aria-valuemin="0"
							aria-valuemax="100"
							aria-label="Progress of {fileName(download)}"
						>
							<div
								class={['h-full rounded-full', failed ? 'bg-bad' : 'bg-accent']}
								style:width="{percent}%"
							></div>
						</div>
					{/if}
					<p
						class={[
							'mt-1.5 flex items-center justify-between gap-3 text-xs',
							failed ? 'text-bad' : 'text-dim'
						]}
					>
						<span class="flex items-center gap-1">
							{#if done}<Check class="size-3.5 text-good" aria-hidden="true" />{/if}
							{statusText(download)}
						</span>
						<span class="shrink-0 tabular-nums">
							{#if done}
								{formatBytes(download.totalBytes)}
							{:else}
								{formatBytes(download.receivedBytes)} of {formatBytes(download.totalBytes)}
							{/if}
						</span>
					</p>
				</li>
			{/each}
		</ul>
		{#if downloadsStore.error}
			<p class="border-t border-line px-4 py-2 text-xs text-bad" role="alert">
				{downloadsStore.error}
			</p>
		{/if}
	</section>
{/if}
