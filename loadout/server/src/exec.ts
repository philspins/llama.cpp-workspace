import { execFile } from 'node:child_process';

export interface ExecResult {
	stdout: string;
	stderr: string;
}

export function run(
	exe: string,
	args: string[],
	timeoutMs = 20000,
	signal?: AbortSignal
): Promise<ExecResult> {
	return new Promise((resolve, reject) => {
		execFile(
			exe,
			args,
			{ timeout: timeoutMs, windowsHide: true, maxBuffer: 16 * 1024 * 1024, signal },
			(error, stdout, stderr) => {
				if (error) reject(error);
				else resolve({ stdout, stderr });
			}
		);
	});
}

export interface ExecuteOptions {
	timeoutMs?: number;
	env?: NodeJS.ProcessEnv;
	cwd?: string;
}

// Like run, but a nonzero exit code is a result, not an error.
export function execute(
	exe: string,
	args: string[],
	options: ExecuteOptions = {}
): Promise<ExecResult & { code: number }> {
	return new Promise((resolve, reject) => {
		execFile(
			exe,
			args,
			{
				timeout: options.timeoutMs ?? 20000,
				windowsHide: true,
				maxBuffer: 16 * 1024 * 1024,
				env: options.env,
				cwd: options.cwd
			},
			(error, stdout, stderr) => {
				const code = error ? (error as { code?: unknown }).code : 0;
				if (typeof code === 'number') resolve({ code, stdout, stderr });
				else reject(error);
			}
		);
	});
}

export function runPowerShell(script: string, timeoutMs = 20000): Promise<ExecResult> {
	return run(
		'powershell.exe',
		['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-Command', script],
		timeoutMs
	);
}
