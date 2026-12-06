# Brand tools

These tools maintain the approved assets in `assets/brand/`. They are development dependencies, not CLI or plugin runtime dependencies. The npm package is private. Do not install Sharp into the generated root plugin manifest.

Use Node.js 22+ and Python 3.11+ for these tools. Pillow 13 no longer supports Python 3.9 or 3.10; use a Python 3.11+ interpreter when creating the virtual environment below. This requirement is specific to brand tooling; the general release tooling and development tests still support Python 3.9+. From the repository root:

```sh
npm ci --prefix scripts/brand --ignore-scripts
python3 -m venv .build/brand-venv
.build/brand-venv/bin/python -m pip install -r scripts/brand/requirements.txt
```

The npm lockfile pins Sharp 0.35.5 and its dependency tree; requirements.txt pins Pillow 13.0.0. Sharp uses the locked prebuilt packages, with install scripts disabled. Both dependency directories are ignored. Keep the pinned versions and lockfile together when upgrading; compare generated assets before accepting changes.

Check reproducibility without updating the checkout:

```sh
.build/brand-venv/bin/python scripts/brand/check.py
```

CI runs this command in its dedicated macOS `brand` job after installing the pinned dependencies, including on dependency-update PRs. The required `test` gate depends on this job. The check keeps baseline outputs outside the generation directory. It copies only the four source inputs (geometry, approved mark/wordmark references and font license) and the four tools, then builds, renders, verifies and exports into an initially empty output tree. The two committed manifests declare the published outputs, including the Runner icon; every declared input/output must be tracked by Git, and undeclared tracked resources are rejected. Generated files must exactly match the declared outputs, inputs, tools and explicit local preview/report list, so a successful no-op, missing export or unexpected file fails. Rebuilt outputs and copied inputs must be byte-identical to their baselines. Local renders and Apple bezel artwork are not copied. Temporary files are removed on success or failure. This check is separate from `scripts/check.py`, so ordinary engineering checks do not require brand dependencies.

Rebuild and check the design kit:

```sh
.build/brand-venv/bin/python scripts/brand/build.py
npm run render --prefix scripts/brand
.build/brand-venv/bin/python scripts/brand/verify.py
```

The verifier rebuilds SVGs in a temporary directory, checks byte equality with the approved references and evaluates raster geometry. Generated previews and validation.json stay ignored. Each report marks manual visual review as `not performed`; automated geometry checks do not constitute visual, recognition or print acceptance. Record any actual manual review separately with the reviewed revision.

Export production assets:

```sh
npm run export --prefix scripts/brand
```

This updates the production brand files, their manifest and the Runner icon. It never modifies `assets/preview/` or Apple bezel artwork. Review the diff and run the shared engineering checks. The skill icon sources and embedded preview favicon are separate consumers; update them explicitly only when changing approved artwork.
