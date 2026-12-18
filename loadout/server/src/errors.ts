// An error whose message is safe to show to the user.
export class HttpError extends Error {
	readonly statusCode: number;

	constructor(statusCode: number, message: string) {
		super(message);
		this.statusCode = statusCode;
	}
}

export const badRequest = (message: string) => new HttpError(400, message);
