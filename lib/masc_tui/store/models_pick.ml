let index key chosen items =
  Option.bind chosen (fun chosen ->
      List.find_index (fun item -> key item = chosen) items)

let item key chosen items = Option.bind (index key chosen items) (List.nth_opt items)
let first key items = Option.map key (List.nth_opt items 0)

let move key by chosen items =
  let count = List.length items in
  let target =
    match index key chosen items with
    | Some index -> index + by
    | None -> if by > 0 then by - 1 else count + by
  in
  Option.map key (List.nth_opt items (Int.max 0 (Int.min (count - 1) target)))
