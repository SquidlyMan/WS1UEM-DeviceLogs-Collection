# Contributing

Reports of what worked, and what did not, on other UEM releases and device platforms are the most useful contribution. See [Not proven live](docs/Testing.md#not-proven-live).

## Issues

Say which tool version (`-Help` shows it), UEM release, device platform, operating system and PowerShell version you used, and add the lines of the activity log that show the problem. **Remove tenant numbers, device names, serial numbers and user names first. Never post a password, API key, cookie or device log.**

## Changes

1. Keep `WS1UEM-DeviceLogs.ps1` a single file without module dependencies, working on PowerShell 7.1 or later on Windows, macOS and Linux.
2. Add or change a test in `tests/`, and the mock server if the behaviour is new.
3. Run the tests: `Invoke-Pester ./tests -Output Detailed`. They need no tenant.
4. Use made-up names only: `CN0000`, `asNNNN`, `ABC1234`, `jsmith`, `example.com`. A test fails on anything that looks like a real tenant number, private address, e-mail address or home folder.
5. Update the guide and the changelog. If the guide changed, rebuild the PDF with `tools/Build-Guide.sh` (needs pandoc and WeasyPrint).

By contributing you agree that your work is released under the [MIT License](LICENSE).

## Making a release

1. Set the version in `$Script:AppVersion`, `CHANGELOG.md`, the README, the guide's title block and `tools/guide/pdf-cover.html`, and rebuild the PDF.
2. Merge, and wait for the tests to pass.
3. Run `pwsh tools/Build-Release.ps1`. It refuses to build if the versions differ, and writes the ZIP and its checksum to `dist/`. (**Code > Download ZIP** is separate: `.gitattributes` limits it to the script and the PDF.)
4. Create the release `v<version>` with both files. Keep the name `WS1UEM-DeviceLogs.zip`: the README's download link depends on it.
