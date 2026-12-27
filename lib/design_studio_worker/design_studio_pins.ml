module Store = Design_studio_store

open Result.Syntax

type place = { draft : int; frame : string; x : int; y : int }
type there = { mark : string option; words : string }
type t = { id : int; design : string; place : place; picture : string option; say : string; at : float; there : there option }

let of_row row =
  let* id = Store.number_at row 0 in
  let* design = Store.text_at row 1 in
  let* draft = Store.number_at row 2 in
  let* frame = Store.text_at row 3 in
  let* x = Store.number_at row 4 in
  let* y = Store.number_at row 5 in
  let* say = Store.text_at row 6 in
  let* at = Store.real_at row 7 in
  let* mark = Store.text_or_null_at row 8 in
  let* words = Store.text_or_null_at row 9 in
  let+ picture = Store.text_or_null_at row 10 in
  { id; design; place = { draft; frame; x; y }; picture; say; at; there = Option.map (fun words -> { mark; words }) words }

let select more =
  "SELECT pins.seq, design, draft, frame, x, y, say, pins.at, mark, words, picture FROM pins \
   LEFT JOIN pin_pictures ON pin_pictures.pin = pins.seq \
   LEFT JOIN pinned_on ON pinned_on.pin = pins.seq LEFT JOIN unpinned ON unpinned.pin = pins.seq \
   WHERE unpinned.pin IS NULL AND " ^ more

let put store ~design ~picture { draft; frame; x; y } say ~now =
  let said = [ Store.text design; Store.number draft; Store.text frame; Store.number x; Store.number y; Store.text say ] in
  Store.write store (fun db ->
      let find () =
        Store.first db (select "design = ? AND draft = ? AND frame = ? AND x = ? AND y = ? AND say = ? AND picture IS ?")
          (said @ [ Store.text_or_null picture ]) of_row in
      let* before = find () in
      match before with
      | Some pin -> Ok pin
      | None ->
        let* () = Store.add db "INSERT INTO pins(design, draft, frame, x, y, say, at) VALUES (?, ?, ?, ?, ?, ?, ?)"
            (said @ [ Store.real now ]) in
        (* Both facts are written in this transaction. Never infer a picture from a later drawing. *)
        let* () = match picture with
          | None -> Ok ()
          | Some sha -> Store.add db "INSERT INTO pin_pictures(pin, picture) VALUES (last_insert_rowid(), ?)"
                          [ Store.text sha ] in
        let* pin = find () in
        Option.to_result pin ~none:"words that were just written are not there")

let lies_on store pin { mark; words } =
  Store.write store (fun db ->
      Store.add db "INSERT INTO pinned_on(pin, mark, words) VALUES (?, ?, ?) ON CONFLICT (pin) DO NOTHING"
        [ Store.number pin.id; Store.text_or_null mark; Store.text words ])

let take_away store ~design id ~now =
  Store.write store (fun db ->
      let* known = Store.first db "SELECT seq FROM pins WHERE seq = ? AND design = ?" [ Store.number id; Store.text design ]
          (fun row -> Store.number_at row 0) in
      match known with
      | None -> Ok false
      | Some id ->
        let+ () = Store.add db "INSERT INTO unpinned(pin, at) VALUES (?, ?) ON CONFLICT (pin) DO NOTHING"
            [ Store.number id; Store.real now ] in
        true)

let of_design db design = Store.rows db (select "design = ? ORDER BY pins.seq DESC") [ Store.text design ] of_row
