export class ValidationError extends Error {}
export class ConflictError extends Error {}
export class NotFoundError extends Error {}
/** Deliberately uniform: never reveals whether the email exists, the password was wrong, or the account is disabled. */
export class AuthError extends Error {
  constructor() {
    super('Invalid credentials');
  }
}
export class ForbiddenError extends Error {}
export class RateLimitError extends Error {
  constructor(public readonly retryAfterSec: number) {
    super('Too many attempts');
  }
}

/** An expected refusal with its own HTTP status and a stable code (the app switches on `code`, never on the message). */
export class CodedError extends Error {
  constructor(
    readonly status: number,
    readonly code: string,
    message: string,
    readonly details: Record<string, unknown> = {},
  ) {
    super(message);
  }
}
