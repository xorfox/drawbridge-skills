#!/usr/bin/env node
// Skill file check.
//
// A skill is a folder: a SKILL.md that the agent reads first, plus the files it hands to the
// project. Installing a skill copies that folder and nothing else, so the two have to agree:
//
//   - every file an agent can reach from a skill is a link in its SKILL.md, and the link is to a
//     file inside the skill folder;
//   - every file beside the SKILL.md is linked from it, so none ships unmentioned.
//
// Links inside code (fenced blocks and inline code) are not links: they are paths in the
// customer's project.
//
//   node scripts/check-skill-files.mjs
//
// It uses only the Node standard library.

import { readdirSync, readFileSync, statSync } from 'node:fs';
import { join, relative, resolve, sep } from 'node:path';

const SKILLS_DIR = 'skills';

// ---------------------------------------------------------------------------
// Skills
// ---------------------------------------------------------------------------

/** Read the name, SKILL.md and folder of every skill: [{ name, dir, skill }] */
function readSkills(skillsDir) {
	return readdirSync(skillsDir, { withFileTypes: true })
		.filter((entry) => entry.isDirectory())
		.map((entry) => entry.name)
		.sort()
		.map((name) => {
			const dir = join(skillsDir, name);
			const skill = join(dir, 'SKILL.md');
			if (!isFile(skill)) throw new Error(`${skill} is missing`);
			return { name, dir, skill };
		});
}

/** Every file in a folder, recursively, as paths relative to it with `/` separators. */
function listFiles(dir, prefix = '') {
	return readdirSync(dir, { withFileTypes: true }).flatMap((entry) => {
		const path = prefix + entry.name;
		if (entry.isDirectory()) return listFiles(join(dir, entry.name), `${path}/`);
		return isFile(join(dir, entry.name)) ? [path] : [];
	});
}

function isFile(path) {
	try {
		return statSync(path).isFile();
	} catch {
		return false;
	}
}

/** `segments` names a path inside `dir`, or returns null when a segment's spelling is off. */
function resolveInside(dir, segments) {
	let current = dir;
	for (const [index, segment] of segments.entries()) {
		const entries = readdirSync(current);
		if (!entries.includes(segment)) return null;
		current = join(current, segment);
		if (index < segments.length - 1 && !statSync(current).isDirectory()) return null;
	}
	return current;
}

// ---------------------------------------------------------------------------
// Links
// ---------------------------------------------------------------------------

/** The prose of a Markdown file: no frontmatter, no fenced blocks, no inline code. */
function prose(markdown) {
	const withoutFrontmatter = markdown.replace(/^---\r?\n[\s\S]*?\r?\n---\r?\n/, '');
	const lines = [];
	let fence = null;
	for (const line of withoutFrontmatter.split(/\r?\n/)) {
		const marker = /^\s{0,3}(`{3,}|~{3,})/.exec(line);
		if (fence) {
			if (marker && marker[1][0] === fence[0] && marker[1].length >= fence.length) fence = null;
			continue;
		}
		if (marker) {
			fence = marker[1];
			continue;
		}
		lines.push(line);
	}
	return lines.join('\n').replace(/(`+)[^\n]*?\1/g, '');
}

/** The destination of every inline link: `[text](destination)`. */
function linkDestinations(text) {
	const destinations = [];
	const pattern = /\[(.+?)\]\(\s*(<[^>\s]*>|[^)\s]+)\s*\)/g; // lazy, so a path with [brackets] in the text still matches
	let match;
	while ((match = pattern.exec(text))) {
		destinations.push(match[2].replace(/^<|>$/g, ''));
	}
	return destinations;
}

/**
 * Where a relative link points: whether that is inside the skill folder, and the path there.
 * Returns null for a link to another site.
 */
function linkPath(skillDir, destination) {
	const withoutFragment = destination.split('#')[0];
	if (!withoutFragment || /^[a-z][a-z\d+.-]*:/i.test(withoutFragment)) return null;
	const target = resolve(skillDir, decodeURIComponent(withoutFragment));
	return {
		inside: target.startsWith(resolve(skillDir) + sep),
		segments: relative(skillDir, target).split(sep).filter(Boolean)
	};
}

// ---------------------------------------------------------------------------
// Entry point
// ---------------------------------------------------------------------------

try {
	const errors = [];
	for (const { name, dir, skill } of readSkills(SKILLS_DIR)) {
		const bundled = listFiles(dir).filter((path) => path !== 'SKILL.md');
		const linked = new Set();

		for (const destination of linkDestinations(prose(readFileSync(skill, 'utf8')))) {
			const link = linkPath(dir, destination);
			if (!link) continue; // another site, not a file in the skill
			if (!link.inside) {
				errors.push(`${skill} links to ${destination}, which is outside the skill folder; only the folder is installed`);
				continue;
			}
			const found = resolveInside(dir, link.segments);
			if (!found) {
				errors.push(`${skill} links to ${destination}, which is not in the skill folder`);
				continue;
			}
			if (statSync(found).isFile()) linked.add(link.segments.join('/'));
		}

		for (const path of bundled) {
			if (!linked.has(path)) {
				errors.push(`${join(dir, path)} is not linked from ${skill}`);
			}
		}
		console.log(`ok     ${name}: ${bundled.length} file${bundled.length === 1 ? '' : 's'} beside SKILL.md`);
	}

	for (const error of errors) {
		console.error(`ERROR  ${error}`);
	}
	if (errors.length) process.exit(1);
} catch (error) {
	console.error(`check-skill-files: ${error.message}`);
	process.exit(1);
}
