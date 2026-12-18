<script lang="ts">
	import type { Settings } from '@loadout/shared';
	import { onMount } from 'svelte';
	import { api } from '#lib/services/api.ts';
	import { enginesStore } from '#lib/stores/engines.svelte.ts';
	import { hardwareStore } from '#lib/stores/hardware.svelte.ts';

	let settings = $state<Settings | null>(null);
	let modelDirs = $state('');
	let engineDirs = $state('');
	let enginePort = $state(8080);
	let hfToken = $state('');
	let message = $state<{ ok: boolean; text: string } | null>(null);
	let saving = $state(false);

	function show(next: Settings) {
		settings = next;
		modelDirs = next.modelDirs.join('\n');
		engineDirs = next.engineDirs.join('\n');
		enginePort = next.enginePort;
		hfToken = '';
	}

	onMount(async () => {
		try {
			show(await api.settings());
		} catch (error) {
			message = { ok: false, text: error instanceof Error ? error.message : String(error) };
		}
	});

	const lines = (text: string) =>
		text
			.split('\n')
			.map((line) => line.trim())
			.filter(Boolean);

	async function save(event: SubmitEvent) {
		event.preventDefault();
		saving = true;
		try {
			show(
				await api.updateSettings({
					modelDirs: lines(modelDirs),
					engineDirs: lines(engineDirs),
					enginePort,
					...(hfToken ? { hfToken } : {})
				})
			);
			message = { ok: true, text: 'Saved.' };
			void hardwareStore.load(true);
			void enginesStore.load();
		} catch (error) {
			message = { ok: false, text: error instanceof Error ? error.message : String(error) };
		} finally {
			saving = false;
		}
	}

	async function clearToken() {
		show(await api.updateSettings({ hfToken: '' }));
		message = { ok: true, text: 'Token removed.' };
	}

	const field =
		'w-full rounded-lg border border-line bg-panel px-3 py-2 font-mono text-sm text-ink placeholder:text-faint';
</script>

<h1 class="mb-8 text-4xl">Settings</h1>

{#if settings}
	<form class="flex max-w-2xl flex-col gap-7" onsubmit={save}>
		<label class="flex flex-col gap-2">
			<span class="font-medium">Model folders</span>
			<span class="text-sm text-dim">
				One per line. Downloads go to the first folder; every folder is scanned for GGUF files.
			</span>
			<textarea class={field} rows="3" bind:value={modelDirs} spellcheck="false"></textarea>
		</label>

		<label class="flex flex-col gap-2">
			<span class="font-medium">Engine folders</span>
			<span class="text-sm text-dim">
				Optional, one per line. Folders that hold an engine build you made or unpacked yourself, for
				example a llama.cpp <span class="font-mono">bin</span> folder.
			</span>
			<textarea class={field} rows="2" bind:value={engineDirs} spellcheck="false"></textarea>
		</label>

		<label class="flex flex-col gap-2">
			<span class="font-medium">Engine port</span>
			<span class="text-sm text-dim">The port a launched model listens on.</span>
			<input class="{field} w-40" type="number" min="1024" max="65535" bind:value={enginePort} />
		</label>

		<label class="flex flex-col gap-2">
			<span class="font-medium">Hugging Face token</span>
			<span class="text-sm text-dim">
				Only needed for gated or private repos. Stored on this machine and never shown again.
				{settings.hfTokenSet ? 'A token is saved.' : 'No token is saved.'}
			</span>
			<div class="flex gap-3">
				<input
					class={field}
					type="password"
					autocomplete="off"
					placeholder={settings.hfTokenSet ? 'Enter a new token to replace it' : 'hf_...'}
					bind:value={hfToken}
				/>
				{#if settings.hfTokenSet}
					<button
						type="button"
						class="shrink-0 rounded-lg border border-line px-4 py-2 text-dim hover:text-ink"
						onclick={clearToken}
					>
						Remove
					</button>
				{/if}
			</div>
		</label>

		<div class="flex items-center gap-4">
			<button
				type="submit"
				disabled={saving}
				class="rounded-lg bg-accent px-5 py-2.5 font-medium text-accent-ink disabled:opacity-60"
			>
				{saving ? 'Saving...' : 'Save'}
			</button>
			{#if message}
				<p class={message.ok ? 'text-good' : 'text-bad'} role="status">{message.text}</p>
			{/if}
		</div>
	</form>
{:else if message}
	<p class="text-bad" role="alert">{message.text}</p>
{/if}
