### Removed

- The log of the tools each Keeper turn and each `tools/list` answer offered
  (`.masc/tool-events/YYYY-MM/DD.jsonl`). No screen, route or command read it.
  A turn's own record keeps what it offered its model, and `.masc/tool_calls`
  keeps the calls. The folder an earlier version left is not pruned any more,
  and you can delete it.
