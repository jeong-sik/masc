### Fixed

- `masc runtime-verify` and the model check of `masc setup` load the managed prompts from the binary before verifying, so an installed binary no longer reports `invalid_configuration` with "Prompt 'runtime_verification.challenge' is missing" (#PRNUM).
