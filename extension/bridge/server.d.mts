export function redactSecrets(input: string): string;
export function collectRepoContext(
  workDir?: string,
  days?: number,
): Array<{ name: string; recentCommits: string[]; techStack: string[] }>;
export function collectClaudeHighlights(claudeDir?: string, days?: number): string[];
export function collectAntigravityHighlights(brainDir?: string, days?: number): string[];
export function buildContext(
  days?: number,
  workDir?: string,
  claudeDir?: string,
  antigravityDir?: string,
): {
  repos: Array<{ name: string; recentCommits: string[]; techStack: string[] }>;
  claudeHighlights: string[];
  generatedAt: number;
};
