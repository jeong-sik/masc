
let json_card ~max_scroll ~delta (m : Model.t) =
  let json_scroll_offset =
    Store_scroll.clamp_scroll ~max_scroll (m.nav.json_scroll_offset + delta)
  in
  ({ m with nav = { m.nav with json_scroll_offset } }, [])

let inspector ~max_scroll ~delta (m : Model.t) =
  let inspector_scroll_offset =
    Store_scroll.clamp_scroll ~max_scroll (m.nav.inspector_scroll_offset + delta)
  in
  ({ m with nav = { m.nav with inspector_scroll_offset } }, [])
