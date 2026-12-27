### Removed

- `GET /api/v1/keepers/<name>/turns/<turn>/events`, which served the events of an
  autonomous turn and waited for more of them with `follow=true`. No screen read
  it. The server still keeps the events in `.masc/keeper_turn_events/`, and the
  dashboard still shows what a turn said last.
