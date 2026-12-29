### Fixed

- Received Prompts updates the selected Keeper's cache readings as turns settle. A measured total can appear before the last request, and an unchanged session counter no longer repeats a previous request's cache percentage. A retry replaces the old prompt and provider input even if their reads were still in flight.
