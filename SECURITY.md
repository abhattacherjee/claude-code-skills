# Security Policy

## Reporting a vulnerability

Please report security issues privately. Do not open a public issue.

Use GitHub's private reporting: go to the **Security** tab of this repository and click **Report a vulnerability**.

Include the plugin or script affected, the steps to reproduce, and the impact you expect. You should get a reply within 7 days.

## Scope

This repository holds Claude Code plugins and skills. Their scripts and hooks run on the machine of whoever installs them. Reports about these are in scope:

- a script, hook or skill that can run commands, leak data or write files the user did not intend
- untrusted input (issue or PR text, web pages, file names) reaching a shell command or an agent instruction
- the CI workflows in `.github/workflows/`
- secrets or personal data in the repository or its history

Maintainers: review contributor PRs as [CONTRIBUTING.md](CONTRIBUTING.md#reviewing-a-contributors-pull-request-maintainers) describes, so the PR's own hooks don't run on your machine.

## Supported versions

Only the latest release on `main` gets security fixes.
