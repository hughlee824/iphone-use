# Engineering tools

Run `python3 scripts/check.py` from the repository root for the shared device-free checks. This is the stable orchestration entry point for local development, CI and release preparation. Tool implementations are grouped by responsibility:

| Directory | Responsibility |
| --- | --- |
| `checks/` | Documentation links and PR title policy. |
| [review/](review/README.md) | Read-only, non-blocking observation of a replaceable GitHub AI reviewer. |
| `tools/` | Checksum-pinned Actionlint and SwiftLint installers and version pins. |
| `release/` | CLI/Runner archives, integrity verification and Homebrew formula generation. |
| `plugin/` | Plugin/skill synchronization, package construction, versions and publication verification. |
| `device/` | Explicit physical-device acceptance and observation utilities; never auto-run phone actions. |
| `device/text-probe/` | Disposable iOS acceptance app and its Xcode project. |
| [brand/](brand/README.md) | Isolated, pinned design-time dependencies and asset generation. |
| `tests/` | Python/Node regression suites and sanitized fixtures for engineering tools. |

First follow the [shared test environment setup](../docs/testing.md#shared-engineering-checks) to create and activate `.build/test-venv` and install the pinned test dependencies. Run the commands below in that environment; reactivate it in a new shell. Then install the check tools:

```sh
python3 scripts/tools/install-actionlint.py
python3 scripts/tools/install-swiftlint.py
python3 scripts/check.py
```

`--suite quick` runs portable workflow/documentation/plugin checks; `--suite native` builds and tests the macOS/iOS code and acceptance tools. The native suite builds the probe without signing and runs ContactFaultHost only with `--help` and `--self-test`; hardware acceptance remains explicit. Outputs belong in ignored `.build/` or `.local/`.

Internal command paths were reorganized with their documentation, tests and workflows. Use the current paths in [contribution rules](../CONTRIBUTING.md), [testing](../docs/testing.md) and [release procedures](../docs/release-setup.md). Do not duplicate implementations or invoke archived tools from `.local/`. Brand dependencies remain separate from the generated root npm manifest.

## Local experiments

[local-data.py](local-data.py) manages new experiments only. It never schedules work, changes an existing device command or imports old captures. Use a fresh ID for each run. Start with a disk check outside the measured interval.

```sh
python3 scripts/local-data.py status
python3 scripts/local-data.py run --expected-gb 0.01 demo-01 -- python3 -c '
import os
from pathlib import Path
root = Path(os.environ["EXPERIMENT_DIR"])
(root / "evidence/sample.txt").write_text("synthetic sample")
(root / "report.md").write_text("Completed one synthetic sample.")
'
python3 scripts/local-data.py verify demo-01
```

`run` executes the supplied command once from the current directory. It passes the absolute `EXPERIMENT_DIR` and `EXPERIMENT_CACHE` paths. Use a foreground command that closes its writers before returning. A successful exit triggers `finish`. On failure or interruption, the run stays protected. Inspect its recorded effects and finish manually once safe. If maintenance fails after the command succeeds, retry maintenance alone.

For a multi-step experiment, use `python3 scripts/local-data.py start --expected-gb 5 trial-01`. Direct existing tools' output options to the appropriate subdirectory under the printed path, `.local/experiments/trial-01/`.

| Path | Retention |
| --- | --- |
| `manifest.json`, `report.md`, `scripts/`, `results/` | Keep the run state, Git revision, report, scripts, patches and summary tables in place. Record any uncommitted changes separately. |
| `evidence/` | Store raw captures, screenshots and detailed logs. The archive keeps one copy of each distinct file's bytes and a path index. Restore recreates ordinary private files and empty directories. Filesystem metadata is not archived. |
| `tmp/` | Only disposable, reproducible files. Successful archival triggers cleanup here. Build symlinks are removed without following their targets. |
| `.local/cache/` | Optional shared cache for dependencies safe to reuse. Isolate incompatible builds by toolchain and configuration. Never auto-pruned. |

After stopping writers and saving the report, run `python3 scripts/local-data.py finish trial-01`. This writes a private ZIP under `.local/archives/`, verifies its index and decompressed SHA-256 values, checks for changed originals, then removes verified evidence and disposable files. The manifest retains the archive checksum and sizes. Evidence must contain ordinary files and directories without links. Keep archives and manifests together on trusted local storage.

Use `finish --defer trial-01` or `run --defer ID -- COMMAND` when other work is measuring performance. Running or unknown managed experiments block maintenance. On macOS, open files under `.local/` also trigger deferral. Old experiments do not register their state, so defer explicitly if uncertain. Once idle, use the following commands as needed.

```sh
python3 scripts/local-data.py archive trial-01
python3 scripts/local-data.py verify
python3 scripts/local-data.py cleanup --dry-run
python3 scripts/local-data.py cleanup --apply trial-01
python3 scripts/local-data.py restore trial-01
```

If a run is still `finished` but its ZIP already exists, retry `archive` with the same ID. It reuses the ZIP only if the full path index and every file's contents match the originals. A mismatch leaves the ZIP, originals and temporary files in place. Never repeat the experiment command to retry archival.

Cleanup defaults to a preview. Applying it requires one archived ID and touches only that run's `tmp/`. Restore refuses a nonempty evidence directory. Use `archive` again to remove an unchanged restored copy. Keep altered evidence separately. No command expires an archive.

`status` reports available disk space and the largest top-level directories in `.local/`, including historical data. It skips the scan when runs are protected. The advisory thresholds are 30 GB to watch growth, 50 GB to archive completed runs, 80 GB to review temporary files and 100 GB to check the next large run's budget. Plan captures above 5 GB in advance and allow extra space for compression. These warnings never terminate an experiment.
