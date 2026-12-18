<script lang="ts">
	import type { Snippet } from 'svelte';

	let {
		open = $bindable(false),
		title,
		confirmLabel,
		onconfirm,
		children
	}: {
		open: boolean;
		title: string;
		confirmLabel: string;
		onconfirm: () => Promise<void>;
		children: Snippet;
	} = $props();

	let dialog = $state<HTMLDialogElement>();
	let busy = $state(false);
	let error = $state<string | null>(null);

	$effect(() => {
		if (open && !dialog?.open) {
			error = null;
			dialog?.showModal();
		} else if (!open && dialog?.open) {
			dialog.close();
		}
	});

	async function confirm() {
		busy = true;
		try {
			await onconfirm();
			open = false;
		} catch (cause) {
			error = cause instanceof Error ? cause.message : String(cause);
		} finally {
			busy = false;
		}
	}
</script>

<dialog
	bind:this={dialog}
	onclose={() => (open = false)}
	class="m-auto w-full max-w-lg rounded-xl border border-line bg-panel p-6 text-ink backdrop:bg-black/60"
>
	<h2 class="mb-3 text-lg">{title}</h2>
	<div class="text-dim">{@render children()}</div>
	{#if error}
		<p class="mt-3 text-bad" role="alert">{error}</p>
	{/if}
	<div class="mt-6 flex justify-end gap-3">
		<button
			type="button"
			class="rounded-lg border border-line px-4 py-2 text-dim hover:text-ink"
			onclick={() => (open = false)}
		>
			Cancel
		</button>
		<button
			type="button"
			disabled={busy}
			class="rounded-lg bg-bad px-4 py-2 font-medium text-accent-ink disabled:opacity-60"
			onclick={confirm}
		>
			{busy ? 'Working...' : confirmLabel}
		</button>
	</div>
</dialog>
