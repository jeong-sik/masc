### Upgrade notes

- `GET /health/ready` and the `startup` object of `GET /health` name one of
  three phases: `blocking`, `ready` or `degraded`. `lazy` is gone. `startup` no
  longer has `pending_lazy_tasks` and `product`.
