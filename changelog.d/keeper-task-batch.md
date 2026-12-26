### Added

- Keeper can use `masc_batch_add_tasks` to submit up to 20 tasks together. If any item is invalid, none are added. Denying `keeper_task_create` also blocks batches. To allow only individual creates, deny `masc_batch_add_tasks`.
