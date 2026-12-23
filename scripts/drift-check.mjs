#!/usr/bin/env node
// Skill drift check.
//
// Every skill declares the package versions it supports in its SKILL.md frontmatter:
//
//   metadata:
//     "@angular/core": "^22"
//     openid-client: "^6"
//
// The upper bound of each range is the last major that was verified by hand. This script
// asks npm for the newest published version of each package and reports any package whose
// newest major is outside that range.
//
// A skill that describes a protocol rather than a library tracks no packages: give it a
// SKILL_CONFIG entry with `versionless: true` and it declares no ranges.
//
//   node scripts/drift-check.mjs --dry-run      report only
//   node scripts/drift-check.mjs --open-issues  also open/close GitHub issues (needs `gh`)
//
// It uses only the npm registry and the Node standard library.

import { execFileSync } from 'node:child_process';
import { appendFileSync, readdirSync, readFileSync } from 'node:fs';
import { join } from 'node:path';

// ---------------------------------------------------------------------------
// Per-skill settings that don't belong in the skills themselves. Real users arrive
// with an app, so these only matter for re-verification: `command` must scaffold a
// blank app non-interactively, in the shape the skill expects, with dependencies
// installed. Keep it to flags that exist in the scaffold tool's `--help`.
// ---------------------------------------------------------------------------

const SKILL_CONFIG = {
	'angular-spa-auth-integration': {
		command: 'npx @angular/cli@latest new drift-check-angular-spa --defaults --skip-git --ai-config none && cd drift-check-angular-spa'
	},
	'angular-ssr-auth-integration': {
		command:
			'npx @angular/cli@latest new drift-check-angular --ssr --defaults --skip-git --ai-config none && cd drift-check-angular'
	},
	'nextjs-auth-integration': {
		command:
			'npx create-next-app@latest drift-check-next --ts --app --no-src-dir --import-alias "@/*" --use-npm --disable-git --no-agent-feedback && cd drift-check-next'
	},
	'react-auth-integration': {
		command:
			'npm create vite@latest drift-check-react -- --template react-ts --no-interactive && cd drift-check-react && npm install'
	},
	'svelte-spa-auth-integration': {
		command:
			'npx sv@latest create drift-check-svelte-spa --template minimal --types ts --no-add-ons --install npm && cd drift-check-svelte-spa'
	},
	'svelte-ssr-auth-integration': {
		command:
			'npx sv@latest create drift-check-svelte-ssr --template minimal --types ts --no-add-ons --install npm && cd drift-check-svelte-ssr'
	},
	// `versionless: true` opts a skill out: it has no `command` (nothing to scaffold) and
	// declares no ranges, so nothing is compared and no issue can name it.
	'api-token-validation': {
		versionless: true
	},
	// Built on Apple's frameworks only: nothing is installed from npm.
	'swift-auth-integration': {
		versionless: true
	}
};

// Where to read about a new major, per package. Packages left out link to their npm page.
const UPGRADE_GUIDES = {
	'@angular/core': 'https://angular.dev/update-guide',
	next: 'https://nextjs.org/docs/app/guides/upgrading',
	'next-auth': 'https://authjs.dev/getting-started/migrating-to-v5'
};

const LABEL = 'skill-drift';
const REGISTRY = 'https://registry.npmjs.org';
const SKILLS_DIR = 'skills';

const ISSUE_MARKER = /<!--\s*drift-check\s+package=(\S+)\s+major=(\d+)\s*-->/;

// ---------------------------------------------------------------------------
// Skills
// ---------------------------------------------------------------------------

/** Read every skill's declared ranges: [{ name, path, ranges: { package: range } }] */
function readSkills(skillsDir) {
	const names = readdirSync(skillsDir, { withFileTypes: true })
		.filter((entry) => entry.isDirectory())
		.map((entry) => entry.name)
		.sort();

	return names.map((name) => {
		const path = join(skillsDir, name, 'SKILL.md');
		const ranges = readDeclaredRanges(path);
		const config = SKILL_CONFIG[name];
		if (!config) {
			throw new Error(`${path} has no entry in SKILL_CONFIG in scripts/drift-check.mjs`);
		}
		if (Object.keys(ranges).length === 0) {
			if (!config.versionless) {
				throw new Error(
					`${path} declares no supported versions. Add them to the frontmatter, e.g.\n\nmetadata:\n  next: "^16"\n\nor, for a skill that tracks no packages, set \`versionless: true\` on its SKILL_CONFIG entry.`
				);
			}
		} else if (!config.command) {
			throw new Error(
				`${path} declares supported versions but its SKILL_CONFIG entry has no \`command\` to re-verify with`
			);
		}
		return { name, path, ranges };
	});
}

/** Extract the flat string-to-string `metadata` map from a SKILL.md's YAML frontmatter. */
function readDeclaredRanges(path) {
	const file = readFileSync(path, 'utf8');
	const match = /^---\r?\n([\s\S]*?)\r?\n---\r?\n/.exec(file);
	if (!match) throw new Error(`${path} has no YAML frontmatter`);

	const lines = match[1].split(/\r?\n/);
	const start = lines.findIndex((line) => /^metadata:\s*$/.test(line));
	if (start === -1) return {};

	const ranges = {};
	for (const line of lines.slice(start + 1)) {
		if (line.trim() === '' || /^\s*#/.test(line)) continue;
		if (!/^\s/.test(line)) break; // next top-level key: the metadata block is over
		const entry = /^\s+("[^"]+"|'[^']+'|[^:#]+?)\s*:\s*("[^"]*"|'[^']*'|[^#]+?)\s*(?:#.*)?$/.exec(line);
		if (!entry) throw new Error(`${path}: can't read frontmatter line "${line.trim()}"`);
		ranges[unquote(entry[1])] = unquote(entry[2]);
	}
	return ranges;
}

function unquote(value) {
	return value.replace(/^["']|["']$/g, '');
}

// ---------------------------------------------------------------------------
// npm registry
// ---------------------------------------------------------------------------

/** Fetch each package's version list: { package: { versions: [..], tags: { .. } } } */
async function fetchPackages(packages) {
	const entries = await Promise.all(
		packages.map(async (name) => {
			const url = `${REGISTRY}/${name.replace('/', '%2F')}`;
			let lastError;
			for (let attempt = 1; attempt <= 3; attempt++) {
				try {
					const response = await fetch(url, {
						headers: { Accept: 'application/vnd.npm.install-v1+json' },
						signal: AbortSignal.timeout(30_000)
					});
					if (response.ok) {
						const metadata = await response.json();
						return [name, { versions: Object.keys(metadata.versions), tags: metadata['dist-tags'] }];
					}
					lastError = new Error(`HTTP ${response.status}`);
				} catch (error) {
					lastError = error;
				}
				await new Promise((resolve) => setTimeout(resolve, 1000 * attempt));
			}
			throw new Error(`could not read ${url} (${lastError.message})`);
		})
	);
	return Object.fromEntries(entries);
}

// ---------------------------------------------------------------------------
// Ranges
// ---------------------------------------------------------------------------

/**
 * The majors a range spans, as { lower, upper } with `upper` exclusive.
 * Handles the range shapes the skills are expected to use (`^22`, `>=20 <23`, `22.x`,
 * and `||` unions of them) and rejects anything else, so an unreadable range fails
 * loudly instead of going unwatched.
 */
function rangeMajors(range) {
	const fail = (why) => {
		throw new Error(`unsupported range "${range}" (${why})`);
	};

	const parts = range.split('||').map((part) => part.trim());
	const bounds = parts.map((part) => {
		const comparators = part.split(/\s+/).filter(Boolean);
		if (comparators.length === 0) fail('empty range');
		const parsed = comparators.map((comparator) => comparatorMajors(comparator, fail));
		const upper = Math.min(...parsed.map((comparator) => comparator.upper));
		const lower = Math.max(0, ...parsed.map((comparator) => comparator.lower));
		if (upper === Infinity) fail('it is open-ended, so a new major would never be flagged');
		return { lower, upper };
	});

	return {
		lower: Math.min(...bounds.map((bound) => bound.lower)),
		upper: Math.max(...bounds.map((bound) => bound.upper))
	};
}

function comparatorMajors(comparator, fail) {
	const version = 'v?(\\d+)(?:\\.(\\d+))?(?:\\.(\\d+))?(?:-[0-9A-Za-z.-]+)?';
	let match;

	// ^22, ~6.9.1: everything inside one major.
	if ((match = new RegExp(`^[~^]${version}$`).exec(comparator))) {
		const major = Number(match[1]);
		if (major === 0) fail('caret and tilde ranges mean something different for 0.x');
		return { lower: major, upper: major + 1 };
	}
	// <23: the exclusive upper bound itself.
	if ((match = new RegExp(`^<${version}$`).exec(comparator))) {
		return { lower: 0, upper: Number(match[1]) };
	}
	// >=22, >21: a lower bound only.
	if ((match = new RegExp(`^[>=]=?${version}$`).exec(comparator))) {
		return { lower: Number(match[1]), upper: Infinity };
	}
	// 22, 22.x, 22.*, =22: a whole major.
	if ((match = new RegExp(`^=?v?(\\d+)(?:\\.(x|\\*))?$`).exec(comparator))) {
		return { lower: Number(match[1]), upper: Number(match[1]) + 1 };
	}
	fail('use a caret range such as "^22", or ">=22 <23"');
}

function parseVersion(version) {
	const match = /^(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.-]+))?$/.exec(version);
	if (!match) return null;
	const [, major, minor, patch, prerelease] = match;
	return {
		major: Number(major),
		minor: Number(minor),
		patch: Number(patch),
		prerelease: prerelease ? prerelease.split('.') : []
	};
}

/** Semver precedence: a < b is negative, a > b is positive. */
function compareVersions(a, b) {
	for (const key of ['major', 'minor', 'patch']) {
		if (a[key] !== b[key]) return a[key] - b[key];
	}
	if (a.prerelease.length === 0 || b.prerelease.length === 0) {
		return b.prerelease.length - a.prerelease.length; // a release outranks any prerelease
	}
	const length = Math.max(a.prerelease.length, b.prerelease.length);
	for (let index = 0; index < length; index++) {
		const left = a.prerelease[index];
		const right = b.prerelease[index];
		if (left === undefined) return -1;
		if (right === undefined) return 1;
		if (left === right) continue;
		const leftNumeric = /^\d+$/.test(left);
		const rightNumeric = /^\d+$/.test(right);
		if (leftNumeric && rightNumeric) return Number(left) - Number(right);
		return leftNumeric ? -1 : 1;
	}
	return 0;
}

// ---------------------------------------------------------------------------
// Evaluation
// ---------------------------------------------------------------------------

/**
 * Compare every skill/package pair against npm.
 * Returns { rows, drifts, errors, unusedConfig }.
 */
function evaluate(skills, registry) {
	const rows = [];
	const drifts = [];
	const errors = [];

	for (const skill of skills) {
		for (const [name, range] of Object.entries(skill.ranges)) {
			const context = `${skill.path} → ${name}`;
			try {
				const bounds = rangeMajors(range);
				const candidates = newestCandidates(registry[name], range.includes('-'));
				const newest = candidates.reduce((top, version) => (compareVersions(version, top) > 0 ? version : top));
				const known = candidates.filter((version) => version.major >= bounds.lower && version.major < bounds.upper);

				if (known.length === 0) {
					throw new Error(`no published version of ${name} falls within "${range}"`);
				}
				const drifting = newest.major >= bounds.upper;
				const row = {
					skill: skill.name,
					path: skill.path,
					package: name,
					range,
					bounds,
					newest,
					status: drifting ? 'drift' : 'ok'
				};
				rows.push(row);
				if (drifting) drifts.push(row);
			} catch (error) {
				errors.push(`${context}: ${error.message}`);
			}
		}
	}

	const unusedConfig = Object.keys(SKILL_CONFIG).filter((name) => !skills.some((skill) => skill.name === name));
	const versionless = skills.filter((skill) => Object.keys(skill.ranges).length === 0).map((skill) => skill.name);
	return { rows, drifts, errors, unusedConfig, versionless };
}

/**
 * The versions that could count as "newest" for a package, oldest first.
 * Prereleases are ignored unless the declared range itself names one, since a range
 * like "^22" makes no claim about betas of the next major.
 */
function newestCandidates(npmPackage, includePrereleases) {
	return npmPackage.versions
		.map(parseVersion)
		.filter((version) => version && (includePrereleases || version.prerelease.length === 0));
}

// ---------------------------------------------------------------------------
// Reporting
// ---------------------------------------------------------------------------

function report({ rows, drifts, errors, unusedConfig, versionless = [] }) {
	console.log(`Checked ${rows.length} declared package ranges across ${unique(rows.map((row) => row.skill)).length} skills.`);
	for (const row of rows.filter((row) => row.status === 'drift')) {
		console.log(`DRIFT  ${row.package} ${format(row.newest)} is out; ${row.skill} declares ${row.range}`);
	}
	for (const row of rows.filter((row) => row.status !== 'drift')) {
		console.log(`ok     ${row.skill} → ${row.package} ${row.range} (newest ${format(row.newest)})`);
	}
	if (versionless.length > 0) {
		console.log(`note   tracks no packages (versionless): ${versionless.join(', ')}`);
	}
	if (unusedConfig.length > 0) {
		console.log(`note   SKILL_CONFIG also lists skills not on this branch: ${unusedConfig.join(', ')}`);
	}
	for (const error of errors) {
		console.error(`ERROR  ${error}`);
	}

	const summary = process.env.GITHUB_STEP_SUMMARY;
	if (summary) {
		const body = [
			'# Skill drift check',
			'',
			'| Skill | Package | Declared | Newest on npm | |',
			'| --- | --- | --- | --- | --- |',
			...rows.map(
				(row) => `| ${row.skill} | \`${row.package}\` | \`${row.range}\` | ${format(row.newest)} | ${row.status === 'drift' ? '⚠️ drift' : '✅'} |`
			),
			'',
			...(versionless.length ? [`Tracks no packages: ${versionless.map((name) => `\`${name}\``).join(', ')}`, ''] : []),
			...errors.map((error) => `- ❗ ${error}`),
			''
		].join('\n');
		appendFileSync(summary, body);
	}

	if (mode === '--dry-run') {
		for (const drift of groupByPackage(drifts)) {
			console.log(`\n----- issue that --open-issues would create -----\n${issueBody(drift)}`);
		}
	}
}

function format(version) {
	const prerelease = version.prerelease.length ? `-${version.prerelease.join('.')}` : '';
	return `${version.major}.${version.minor}.${version.patch}${prerelease}`;
}

function groupByPackage(drifts) {
	const groups = new Map();
	for (const drift of drifts) {
		const key = `${drift.package}@${drift.newest.major}`;
		groups.set(key, [...(groups.get(key) ?? []), drift]);
	}
	return [...groups.values()];
}

// ---------------------------------------------------------------------------
// Issues
// ---------------------------------------------------------------------------

/** One open issue per drifted package and major; close the ones that are resolved. */
function syncIssues(drifts) {
	const wanted = groupByPackage(drifts);
	const open = listOpenIssues();
	const openByKey = new Map(
		open.map((issue) => [issueKeyFromBody(issue.body), issue]).filter(([key]) => key !== null)
	);

	ensureLabel();
	for (const drift of wanted) {
		const key = issueKey(drift);
		const title = issueTitle(drift);
		const existing = openByKey.get(key);
		if (!existing) {
			const url = gh('issue', 'create', '--label', LABEL, '--title', title, '--body', issueBody(drift));
			console.log(`opened ${url}`);
		} else if (existing.title !== title) {
			// The set of affected skills changed: refresh the issue rather than open a sibling.
			gh('issue', 'edit', String(existing.number), '--title', title, '--body', issueBody(drift));
			console.log(`updated #${existing.number} for ${key}`);
		} else {
			console.log(`already open as #${existing.number} for ${key}`);
		}
	}

	const unresolved = new Set(wanted.map(issueKey));
	for (const issue of open) {
		const key = issueKeyFromBody(issue.body);
		if (key && !unresolved.has(key)) {
			gh(
				'issue',
				'close',
				String(issue.number),
				'--comment',
				'The affected skills now declare this major as supported, so this is resolved.'
			);
			console.log(`closed #${issue.number} (${issue.title})`);
		}
	}
}

/** `drift` is every row for one package and major, so they all agree on the key. */
function issueKey(drift) {
	return `${drift[0].package}@${drift[0].newest.major}`;
}

function issueKeyFromBody(body) {
	const match = ISSUE_MARKER.exec(body ?? '');
	return match ? `${match[1]}@${match[2]}` : null;
}

function issueTitle(drift) {
	const skills = unique(drift.map((row) => row.skill));
	return `${issueKey(drift)} released — verify ${skills.join(', ')}`;
}

/** The issue is a runbook: what changed, and for each affected skill, how to re-verify it. */
function issueBody(drift) {
	const { package: name, newest } = drift[0];
	const links = [`[npm](https://www.npmjs.com/package/${name}/?activeTab=versions)`];
	if (UPGRADE_GUIDES[name]) links.push(`[upgrade guide](${UPGRADE_GUIDES[name]})`);

	const sections = drift.map((row) => {
		const watched = Object.keys(readDeclaredRanges(row.path));
		return [
			`### ${row.skill}`,
			'',
			`Declares \`${name} ${row.range}\`.`,
			'',
			'Scaffold, from the repo root:',
			'',
			'```sh',
			`mkdir -p ../drift-check && cd ../drift-check && ${SKILL_CONFIG[row.skill].command}`,
			'```',
			'',
			'Prompt to paste into an agent session that can see the skill:',
			'',
			'```text',
			`Use the ${row.skill} skill to add Drawbridge login to a brand-new app.`,
			'',
			'- Scaffold it fresh, outside this repo, by running:',
			`  mkdir -p ../drift-check && cd ../drift-check && ${SKILL_CONFIG[row.skill].command}`,
			'- Leave the dev server running on its default port when you hand off.',
			`- Finish by listing the installed versions of ${watched.join(', ')}.`,
			'```',
			'',
			`Then complete the login checklist the agent hands you (the last step of the skill).`
		].join('\n');
	});

	return [
		`<!-- drift-check package=${name} major=${newest.major} -->`,
		`**${name} ${format(newest)}** is on npm. The skills below do not declare support for major ${newest.major}, so they have not been verified against it.`,
		'',
		links.join(' · '),
		'',
		'## Re-verify each affected skill',
		'',
		...sections.flatMap((section) => [section, '']),
		'## To resolve',
		'',
		'- **Login works:** raise the range in each skill\'s frontmatter `metadata` (e.g. `"^22"` → `">=22 <24"`) and update its "Tested stack" line.',
		'- **Login fails:** fix the skill for the new major, then update the range and "Tested stack" line the same way.',
		'',
		'This issue closes itself on the next weekly check once every skill above declares the new major.'
	].join('\n');
}

function listOpenIssues() {
	const json = gh('issue', 'list', '--label', LABEL, '--state', 'open', '--limit', '500', '--json', 'number,title,body');
	return JSON.parse(json);
}

function ensureLabel() {
	try {
		gh('label', 'create', LABEL, '--color', 'D93F0B', '--description', 'A package has a new major the skills have not been verified against');
	} catch (error) {
		// `gh` reports an existing label as an HTTP 422, not a success.
		if (!/already exists/i.test(error.message)) throw error;
	}
}

function gh(...args) {
	try {
		return execFileSync('gh', args, { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] }).trim();
	} catch (error) {
		const detail = String(error.stderr ?? '').trim();
		throw new Error(`gh ${args.slice(0, 2).join(' ')} failed${detail ? `: ${detail}` : ` (exit ${error.status})`}`);
	}
}

function unique(values) {
	return [...new Set(values)];
}

// ---------------------------------------------------------------------------
// Entry point
// ---------------------------------------------------------------------------

const args = process.argv.slice(2);
const mode = args.length === 1 && ['--dry-run', '--open-issues'].includes(args[0]) ? args[0] : null;
if (!mode) {
	console.error('usage: node scripts/drift-check.mjs <--dry-run | --open-issues>');
	process.exit(2);
}

try {
	const skills = readSkills(SKILLS_DIR);
	const packages = unique(skills.flatMap((skill) => Object.keys(skill.ranges)));
	const registry = await fetchPackages(packages);
	const results = evaluate(skills, registry);
	report(results);

	if (mode === '--open-issues') {
		syncIssues(results.drifts);
	}
	process.exit(results.errors.length ? 1 : 0);
} catch (error) {
	console.error(`drift-check: ${error.message}`);
	process.exit(1);
}
