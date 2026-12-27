### Removed

- `startup_abort_eligible` under `paths` in the answer of `GET /health`. It was
  always the value of `startup_rejected` beside it.
- `is_remote` on each branch in the answers of
  `GET /api/v1/repositories/<id>/branches` and `POST /api/v1/repositories/<id>/sync`.
  It was always `false`: a branch of origin is listed by its short name.
