module Database = Radio_store_database
module Db = Addon_database
module Laws = Radio_panel_laws
module Panel = Radio_store_panel
module Piece = Radio_store_piece
module Script = Radio_store_script
module Signals = Radio_store_signals

open Result.Syntax

(* Read only the active queue. Decide before changing any piece: the song
   must still see the status that its introduction had at the same instant. *)
let expired ?channel db ~now =
  let oldest = Piece.oldest ~now in
  let read row =
    let* kept = Piece.read row 0 in
    let* intro = Piece.read row Piece.width in
    let intro = Option.map (fun (line : Piece.kept) -> line.piece) intro in
    match kept with
    | Some { piece; _ } when Laws.expires oldest piece intro -> Ok (Some piece.pc_id)
    | Some _ -> Ok None
    | None -> Error "missing piece in the active queue" in
  let* found =
    Database.rows db
      (Printf.sprintf
         "SELECT %s, %s FROM segments s INDEXED BY idx_segments_active \
          LEFT JOIN track_intros t ON t.track_segment_id = s.id \
          LEFT JOIN segments i ON i.id = t.intro_segment_id WHERE s.status = 'queued' \
          AND (?1 IS NULL OR s.channel = ?1)"
         (Piece.columns "s") (Piece.columns "i"))
      [ Db.text_or_null channel ] read in
  Ok (List.filter_map Fun.id found)

let check db ~channel ~now =
  let* ids = expired ~channel db ~now in
  match ids with
  | [] -> Ok ()
  | _ :: _ -> Error "The channel still has expired queue entries"

let queue db ~now =
  let* ids = expired (Database.reading db) ~now in
  let drop id =
    (* No end for a recording nobody heard. Dating its end today would
       keep its sound for another week. *)
    let* changed =
      Database.change db "UPDATE segments SET status = 'cancelled' WHERE id = ? AND status = 'queued'"
        [ Db.text id ] in
    if changed = 1 then Ok () else Error "the queue changed during expiry" in
  let* () = Masc_result_list.iter drop ids in
  let* pairs = Masc_result_list.map (fun id -> Script.cancel_unplayed db id Script.Expired ~at:now) ids in
  let removed = ids @ List.concat pairs in
  let* () = Masc_result_list.iter (Panel.expire_piece db ~now) removed in
  Ok removed

let on_boot db ~installation ~outputs ~now =
  let* ids = queue db ~now in
  let* () = Panel.withdraw_unheard db ~now in
  let* () = Signals.outputs_changed db ~outputs ~now in
  let* pairs = Script.recover_notices db ~installation ~now in
  let* () = Masc_result_list.iter (Panel.expire_piece db ~now) pairs in
  Ok (ids @ pairs)
