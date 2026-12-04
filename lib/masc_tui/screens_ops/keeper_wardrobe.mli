val draw :
  time:float option -> name:string -> theme:Masc_tui_core.Theme.t -> lang:Masc_tui_core.Say.lang ->
  preview:Keeper_portrait_item.t option -> portrait_style:Keeper_portrait_style.t option ->
  scene:Keeper_portrait_scene.t option -> memory_scene:Masc_tui_store.Work_store.scene_result option ->
  freshness:Masc_tui_core.Observed.freshness -> request_available:bool ->
  Masc_tui_term.Cell_grid.t -> rect:Masc_tui_core.Rect.t ->
  Masc_tui_protocol.Wire_wardrobe.t -> int
