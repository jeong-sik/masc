module Json = Signal_triggers.Json
module Text = Signal_triggers.Text

type line = { text : string; cut : bool }
type t = { most : int; kept : Buffer.t; mutable cut : bool }

let create most = { most; kept = Buffer.create 256; cut = false }

let add t part =
  let room = t.most - Buffer.length t.kept in
  if String.length part <= room then Buffer.add_string t.kept part
  else begin
    Buffer.add_substring t.kept part 0 room;
    t.cut <- true
  end

let ended t =
  let line = { text = Buffer.contents t.kept; cut = t.cut } in
  Buffer.clear t.kept;
  t.cut <- false;
  line

let feed t bytes = match String.split_on_char '\n' bytes with
  | [] -> []
  | first :: rest ->
    add t first;
    List.rev (List.fold_left (fun lines part ->
        let line = ended t in
        add t part;
        line :: lines) [] rest)

let last t = if Buffer.length t.kept > 0 || t.cut then Some (ended t) else None
let clean text = Text.strip (Text.decode_replace text)

let said text = match Json.of_string text with
  | Ok data -> [ "format", `String "json"; "data", data ]
  | Error _ -> [ "format", `String "text"; "text", `String text ]

let chunk = 4096

let read clock source ~within each =
  let space = Cstruct.create chunk in
  let rec next () =
    match Eio.Time.with_timeout clock within (fun () -> Ok (Eio.Flow.single_read source space)) with
    | Ok length -> if each (Cstruct.to_string space ~len:length) then next () else false
    | Error `Timeout -> true
    | exception (End_of_file | Eio.Io _) -> true in
  next ()
