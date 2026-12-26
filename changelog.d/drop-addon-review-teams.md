### Removed

- What the dashboard and the server had for review teams of a plugin, which no
  plugin uses any more: the model assignment panel (모델 배정), the check and
  vote records in the question workshop, the `review_panel_v1` and
  `workshop_checks_v1` tools they asked a plugin for, the `route_guard` of an
  exact-output request with its `guarded_model_unavailable` and
  `guarded_turn_rerouted` refusals, and the GraphQL fields `reviewModel`,
  `reviewModelCatalog` and `takesJobs`. The model of a plugin's output is still
  chosen as an internal job on the Models screen, and its signals are still
  handed to a Keeper or a team on the Add-on screen (담당자 연결).

### Fresh state required

- An exact-output request with a `route_guard` is not read any more. A plugin
  that lists one has its whole list refused: leave the field out. A stored one
  makes `validate-stores` refuse the store: stop the server and delete the files
  that its `fresh state:` line names below `<base-path>/.masc/lane-addons/`.
