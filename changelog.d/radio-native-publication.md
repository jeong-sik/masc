### Changed

- Run `scripts/install-radio` to preview or publish a station. The MASC installer upgrades it with the add-on worker from the same build. The station keeps its own interpreter and Patchbay connections. Publication runs without starting Python. Rerunning the installer recovers an interruption between patch and declaration replacement and preserves later edits.
- Stations with a separate `--config-dir` get their own package directory. On first republication, use `receiver_packages` from the receipt for the public receiver's `--packages` argument and restart that receiver. Earlier shared packages stay in place.
