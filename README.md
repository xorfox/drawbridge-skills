# drawbridge-skills

Agent skills for the Drawbridge project. Each skill is a folder in `skills/`: a `SKILL.md` that the agent reads first, and the files it adds to a project beside it.

## Install a skill

Installing a skill is the supported way to load it. The installer is [`skills`](https://github.com/vercel-labs/skills) (Node 22.20 or later). It copies the whole skill folder, `SKILL.md` and files alike, into your agent's skills directory.

```sh
# Every skill, into the current project
npx skills add xorfox/drawbridge-skills

# One skill
npx skills add xorfox/drawbridge-skills --skill react-auth-integration

# For the user rather than one project
npx skills add xorfox/drawbridge-skills --skill react-auth-integration -g
```

To see the skills on offer before installing any: `npx skills add xorfox/drawbridge-skills --list`.

The installer picks the agents it finds on the machine. To name them, and to skip prompts: `npx skills add xorfox/drawbridge-skills --skill react-auth-integration -a claude-code -y`. Agent IDs are in the installer's [supported agents](https://github.com/vercel-labs/skills/blob/main/docs/agents.md) list.

## Writing a skill

Code that an agent copies into a customer's project ships as a file beside the `SKILL.md`, not inside it, and the `SKILL.md` links to it: `[files/src/auth.ts](files/src/auth.ts)`. A file goes under `files/` at the path it takes in the customer's project, as in `files/src/lib/oidc.ts`. A part of a file the project already has goes in `files/fragments/`. Commands, environment values and one-line edits stay in the `SKILL.md`.

[`scripts/check-skill-files.mjs`](scripts/check-skill-files.mjs) runs on pull requests and fails when a `SKILL.md` links to a file that is not in the skill folder, or when a file beside a `SKILL.md` is not linked from it.

## Skill drift check

Each skill declares the package versions it supports in its SKILL.md frontmatter, as semver ranges:

```yaml
metadata:
  react: "^19"
```

The upper bound of a range is the last major that was verified by hand. A weekly GitHub Actions run ([`scripts/drift-check.mjs`](scripts/drift-check.mjs)) compares those ranges with the newest version on npm and opens a labeled issue for any package that has a newer major. The issue is a runbook: it contains the scaffold command and the prompt to paste into an agent session, and the skill's own last step hands you a login checklist.

When a skill is verified on the new major, raise its range and update its "Tested stack" line. The issue closes itself on the next weekly run. The same workflow runs on pull requests that touch a skill, where it only validates the ranges.

A skill that describes a protocol rather than a library tracks no packages. It declares no ranges and has a `SKILL_CONFIG` entry in `scripts/drift-check.mjs` with `versionless: true`; the check then only lists it as tracking nothing. Every skill needs an entry in `SKILL_CONFIG`, whichever kind it is.
