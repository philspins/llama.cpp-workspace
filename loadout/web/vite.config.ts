import adapter from '@sveltejs/adapter-static';
import { sveltekit } from '@sveltejs/kit/vite';
import { vitePreprocess } from '@sveltejs/vite-plugin-svelte';
import tailwindcss from '@tailwindcss/vite';
import { defineConfig } from 'vite';

const SERVER_ORIGIN = process.env.LOADOUT_SERVER_ORIGIN ?? 'http://127.0.0.1:8642';

export default defineConfig({
	plugins: [
		tailwindcss(),
		sveltekit({
			adapter: adapter({ assets: 'dist', fallback: 'index.html', pages: 'dist', strict: true }),
			paths: { relative: true },
			preprocess: [vitePreprocess()],
			router: { type: 'hash' }
		})
	],
	server: {
		proxy: {
			'/api': {
				changeOrigin: true,
				// the server only takes requests that look like its own page
				configure: (proxy) => {
					proxy.on('proxyReq', (req) => req.removeHeader('origin'));
				},
				target: SERVER_ORIGIN
			}
		}
	}
});
