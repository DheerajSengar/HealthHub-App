import { randomUUID } from 'node:crypto';
import { mkdir, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { createTransport } from 'nodemailer';

export interface Mail {
  to: string;
  subject: string;
  text: string;
}

/** Sends email. The rest of the service never knows which provider is behind it (any SMTP account works). */
export interface Mailer {
  readonly name: string;
  send(mail: Mail): Promise<void>;
}

class SmtpMailer implements Mailer {
  readonly name = 'smtp';
  private readonly transport;
  constructor(url: string, private readonly from: string) {
    this.transport = createTransport(url);
  }
  async send(m: Mail): Promise<void> {
    await this.transport.sendMail({ from: this.from, to: m.to, subject: m.subject, text: m.text });
  }
}

/**
 * Development only: "sends" by writing a text file into a git-ignored folder on this computer, so a reset code can be
 * read without an email account. Codes are never printed to the log and never returned by the API.
 */
export class FolderMailer implements Mailer {
  readonly name = 'folder';
  constructor(readonly dir: string) {}
  async send(m: Mail): Promise<void> {
    await mkdir(this.dir, { recursive: true });
    const stamp = new Date().toISOString().replace(/[:.]/g, '-');
    await writeFile(join(this.dir, `${stamp}-${randomUUID().slice(0, 8)}.txt`), `To: ${m.to}\nSubject: ${m.subject}\n\n${m.text}\n`, 'utf8');
  }
}

/**
 * SMTP_URL + MAIL_FROM -> real email. Without them: the folder in development, and NOTHING in production (the
 * password-reset endpoint then says it is unavailable instead of pretending a code is on its way).
 */
export function mailerFromEnv(env: NodeJS.ProcessEnv = process.env): Mailer | null {
  if (env.SMTP_URL) {
    if (!env.MAIL_FROM) throw new Error('SMTP_URL is set, so MAIL_FROM is needed too (for example "CareConnect <no-reply@your-domain>")');
    if (env.NODE_ENV === 'production' && env.SMTP_URL.startsWith('smtp://') && !/[?&]requireTLS=true\b/.test(env.SMTP_URL)) {
      throw new Error('SMTP_URL must be encrypted in production: use smtps://, or smtp://...?requireTLS=true');
    }
    return new SmtpMailer(env.SMTP_URL, env.MAIL_FROM);
  }
  if (env.NODE_ENV === 'production') return null;
  return new FolderMailer(join(process.cwd(), '.dev-mail'));
}
