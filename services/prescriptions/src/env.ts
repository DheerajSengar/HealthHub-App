import { existsSync } from 'node:fs';
import { join } from 'node:path';

/**
 * Loads THIS service's own settings file (".env" in the service folder) into process.env.
 * Variables that are already set (a real environment, Docker, CI) always win over the file, so production never
 * depends on a file being present. Returns the file that was loaded, or null when there is none.
 */
export function loadLocalEnv(file: string = join(process.cwd(), '.env')): string | null {
  if (!existsSync(file)) return null;
  process.loadEnvFile(file);
  return file;
}
