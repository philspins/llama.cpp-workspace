import { HttpError } from '../errors.ts';

const HF_BASE_URL = 'https://huggingface.co';
const TREE_MAX_PAGES = 10;
const REPO_ID = /^[A-Za-z0-9][\w.-]*\/[A-Za-z0-9][\w.-]*$/;

// Fields the list endpoint leaves out unless asked.
const LIST_EXPAND = ['downloads', 'gguf', 'lastModified', 'likes', 'siblings', 'tags', 'gated'];

export interface RawModel {
	id: string;
	downloads?: number;
	likes?: number;
	lastModified?: string;
	gated?: boolean | string;
	tags?: string[];
	gguf?: { total?: number; context_length?: number };
	siblings?: { rfilename: string }[];
	cardData?: { license?: string | string[]; base_model?: string | string[] };
}

export interface RawTreeEntry {
	type: string;
	path: string;
	size?: number;
	lfs?: { oid?: string; size?: number };
}

export type Fetch = typeof fetch;

export function assertRepoId(repo: unknown): asserts repo is string {
	if (typeof repo !== 'string' || repo.length > 200 || !REPO_ID.test(repo) || repo.includes('..')) {
		throw new HttpError(400, 'not a Hugging Face repo id (expected "owner/name")');
	}
}

export function resolveUrl(repo: string, filePath: string): string {
	const encoded = filePath.split('/').map(encodeURIComponent).join('/');
	return `${HF_BASE_URL}/${repo}/resolve/main/${encoded}`;
}

export class HfClient {
	private readonly getToken: () => string;
	private readonly fetchImpl: Fetch;

	constructor(getToken: () => string, fetchImpl: Fetch = fetch) {
		this.getToken = getToken;
		this.fetchImpl = fetchImpl;
	}

	headers(): Record<string, string> {
		const token = this.getToken();
		return {
			'user-agent': 'loadout',
			...(token ? { authorization: `Bearer ${token}` } : {})
		};
	}

	private async get(url: string): Promise<Response> {
		let response: Response;
		try {
			response = await this.fetchImpl(url, { headers: this.headers() });
		} catch (error) {
			throw new HttpError(502, `could not reach Hugging Face: ${(error as Error).message}`);
		}
		if (response.status === 401 || response.status === 403) {
			throw new HttpError(
				403,
				'Hugging Face refused access. For a gated or private repo, accept its terms on huggingface.co and add a token in Settings.'
			);
		}
		if (response.status === 404) throw new HttpError(404, 'not found on Hugging Face');
		if (!response.ok) throw new HttpError(502, `Hugging Face answered ${response.status}`);
		return response;
	}

	async search(
		query: string,
		sort: string,
		limit: number,
		tags: string[] = []
	): Promise<RawModel[]> {
		const url = new URL(`${HF_BASE_URL}/api/models`);
		// repeated filters must all match
		for (const tag of ['gguf', ...tags]) url.searchParams.append('filter', tag);
		url.searchParams.set('sort', sort);
		url.searchParams.set('direction', '-1');
		url.searchParams.set('limit', String(limit));
		if (query) url.searchParams.set('search', query);
		for (const field of LIST_EXPAND) url.searchParams.append('expand[]', field);
		return (await (await this.get(url.href)).json()) as RawModel[];
	}

	async details(repo: string): Promise<RawModel> {
		return (await (await this.get(`${HF_BASE_URL}/api/models/${repo}`)).json()) as RawModel;
	}

	async tree(repo: string): Promise<RawTreeEntry[]> {
		const files: RawTreeEntry[] = [];
		let url: string | null = `${HF_BASE_URL}/api/models/${repo}/tree/main?recursive=true`;
		for (let page = 0; url !== null && page < TREE_MAX_PAGES; page++) {
			const response: Response = await this.get(url);
			const entries = (await response.json()) as RawTreeEntry[];
			files.push(...entries.filter((entry) => entry.type === 'file'));
			const next = /<([^>]+)>;\s*rel="next"/.exec(response.headers.get('link') ?? '');
			// follow pages on the same site only
			url = next && next[1].startsWith(`${HF_BASE_URL}/`) ? next[1] : null;
		}
		return files;
	}
}
