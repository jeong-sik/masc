### Changed

- **Setup opens the dashboard even when no model is connected yet.** Leaving the models for later used to end setup with no screen open, and `masc` then asked for a model again. Setup now goes on, starts the server and opens the Models screen, where you connect one. `masc setup --models-later` does the same without the setup screens.
- Leaving the sandbox for later no longer ends setup. The dashboard opens, and each Keeper names its sandbox when it is created.
