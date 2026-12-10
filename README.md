# drawbridge-skills

Agent skills for the Drawbridge project.

## Skill drift check

Each skill declares the package versions it supports in its SKILL.md frontmatter, as semver ranges:

```yaml
metadata:
  react: "^19"
```

The upper bound of a range is the last major that was verified by hand. A weekly GitHub Actions run ([`scripts/drift-check.mjs`](scripts/drift-check.mjs)) compares those ranges with the newest version on npm and opens a labeled issue for any package that has a newer major. The issue is a runbook: it contains the scaffold command and the prompt to paste into an agent session, and the skill's own last step hands you a login checklist.

When a skill is verified on the new major, raise its range and update its "Tested stack" line. The issue closes itself on the next weekly run. The same workflow runs on pull requests that touch a skill, where it only validates the ranges.

A skill that describes a protocol rather than a library tracks no packages. It declares no ranges and has a `SKILL_CONFIG` entry in `scripts/drift-check.mjs` with `versionless: true`; the check then only lists it as tracking nothing. Every skill needs an entry in `SKILL_CONFIG`, whichever kind it is.
