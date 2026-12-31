# Contributing to BIM Bridge

Thank you for helping improve BIM Bridge. The project is an early release
candidate, so reproducible reports and narrowly scoped changes are especially
valuable.

## Before your first commit

Use the GitHub noreply address shown in your account email settings for both
Git identities. Enable email privacy and protection against command line pushes
that reveal your email. Review and run `python eng/install_privacy_hooks.py`
once per clone with Python 3.10 or later. Rerun it after a guard or Python update.
Linked worktrees share the installed hooks. If you use a custom hook directory,
wire `eng/check_public_content.py --staged` into pre-commit and
`eng/check_public_content.py --pre-push` into pre-push, passing Git's input.

The local hooks check the index and the complete history of outgoing refs,
including commits that later removed a file. Inspect reported object IDs locally.
Never paste the matched content into an issue or public log. CI reports problems
after upload, so run the local checks before publishing from another clone.

Before uploading a Host archive, run
`python eng/check_public_content.py --archive PATH_TO_FINAL_ZIP` on the exact
signed distribution. Do not publish a failed scan. Keep build paths neutral,
omit development manifests, caches and debug symbols, and review binary metadata
and third-party notices separately. A Git hook cannot inspect a browser upload.

## Repository language

Use English for all repository-facing content, including documentation, source
comments, plugin metadata, commit messages, pull requests, issue templates, and
release notes. Keep the canonical installation prompts and examples in English.

## Before opening an issue

- Search existing issues and the release notes.
- Remove document contents, paths, usernames, tokens, and other sensitive data
  from logs and screenshots.
- Include Windows, Codex, Autodesk, Python, and BIM Bridge versions.
- Reproduce write failures in a disposable drawing or model.

Security vulnerabilities must be reported privately according to
[SECURITY.md](SECURITY.md).

## Development workflow

1. Read [the architecture contract](docs/architecture.md) before making a
   code, build, test, manifest, packaging, or installer change. Update it in
   the same change if the implementation changes an architectural decision.
2. Fork the repository and create a focused branch.
3. Keep Autodesk-version-specific code behind the runtime-family and API
   compatibility boundaries defined by the architecture contract.
4. Preserve loopback-only transport, bearer-token authentication, bounded
   execution, and the single active-adapter approval layer.
5. Add or update tests for behavioral changes.
6. Run the relevant automated tests and describe any required live Autodesk
   validation in the pull request.

Do not commit Autodesk documents, local connector descriptors, provider build
artifacts, tokens, credentials, or proprietary Autodesk assemblies.

## Developer Certificate of Origin

Contributions use the Developer Certificate of Origin 1.1. Sign off each commit
to certify that you have the right to submit it under this project's license:

```text
Signed-off-by: Your Name <your-email@example.com>
```

Git can add the sign-off automatically:

```powershell
git commit -s
```

See https://developercertificate.org/ for the full certificate text.

## License

New contributions must be compatible with the public
[PolyForm Noncommercial License 1.0.0](LICENSE). A DCO sign-off certifies the
right to submit; it does not transfer copyright or authorize the maintainer
to issue separate commercial licenses for someone else's contribution.

Until a legally reviewed contributor agreement expressly authorizing both
public and commercial licensing is in place, external code and documentation
contributions must not be merged into the dual-licensed original code.
Copyright owners retain their rights. Do not treat opening a pull request or
signing the DCO as consent to commercial relicensing. Reports and suggestions
remain welcome. Previously submitted Apache-2.0 contributions and third-party
components retain their existing licenses and notices. See
[the transition record](docs/license-transition.md).
