import { describe, expect, it } from 'vitest';
import { isAllowedOrigin, isLocalHost } from '../src/security.ts';

describe('isLocalHost', () => {
	it('accepts loopback names with or without a port', () => {
		expect(isLocalHost('127.0.0.1:8642')).toBe(true);
		expect(isLocalHost('localhost')).toBe(true);
		expect(isLocalHost('[::1]:8642')).toBe(true);
	});

	it('rejects other names', () => {
		expect(isLocalHost(undefined)).toBe(false);
		expect(isLocalHost('evil.example:8642')).toBe(false);
		expect(isLocalHost('127.0.0.1.evil.example')).toBe(false);
	});
});

describe('isAllowedOrigin', () => {
	const host = '127.0.0.1:8642';

	it('accepts no origin and the same origin', () => {
		expect(isAllowedOrigin(undefined, host)).toBe(true);
		expect(isAllowedOrigin('http://127.0.0.1:8642', host)).toBe(true);
	});

	it('rejects another site, another port and bad values', () => {
		expect(isAllowedOrigin('https://evil.example', host)).toBe(false);
		expect(isAllowedOrigin('http://127.0.0.1:9999', host)).toBe(false);
		expect(isAllowedOrigin('null', host)).toBe(false);
	});
});
