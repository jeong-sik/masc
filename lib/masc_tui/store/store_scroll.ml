let default_viewport_rows = 15

let past_the_end = 100_000

let adjust_scroll ?(viewport_rows = default_viewport_rows) ~scroll selected =
  let vr = max 1 viewport_rows in
  let scroll = max 0 scroll in
  let selected = max 0 selected in
  if selected < scroll then selected
  else if selected >= scroll + vr then max 0 (selected - vr + 1)
  else scroll

let follow ~viewport_rows ~scroll ~from selected =
  let scroll = adjust_scroll ~viewport_rows ~scroll from in
  adjust_scroll ~viewport_rows ~scroll selected

let adjust_grouped_scroll ?(viewport_rows = default_viewport_rows) ~scroll
    ~header_row vis_row =
  let vr = max 1 viewport_rows in
  let scroll = max 0 scroll in
  let vis_row = max 0 vis_row in
  let header_row = max 0 header_row in
  let top_row = if vr >= 2 then min header_row vis_row else vis_row in
  if vis_row - top_row >= vr then
    adjust_scroll ~viewport_rows:vr ~scroll vis_row
  else if top_row < scroll then top_row
  else if vis_row >= scroll + vr then max 0 (vis_row - vr + 1)
  else scroll

let clamp_scroll ?max_scroll offset =
  let non_neg = max 0 offset in
  match max_scroll with
  | None -> non_neg
  | Some hi -> min (max 0 hi) non_neg
