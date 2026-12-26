### Changed

- An alert names the account and the model as the Models screen does: “OpenRouter A” and “gpt-6.2-sol (Codex A)” instead of ids such as `router-a.deepseek-deepseek-v4-flash-max-context-200000`. `GET /api/v1/runtime/alerts` gives `accounts`, `models` and `release_model`. `slot_ids` and `release_runtime_id` are gone.
