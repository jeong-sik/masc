module Projection = Server_keeper_chat_agui_projection

type resume =
  | Whole_turn
  | From_seq of int

let resume_of_wire = function
  | None -> Some Whole_turn
  | Some seq -> if seq >= 0 then Some (From_seq seq) else None
;;

let resume_to_string = function
  | Whole_turn -> "whole_turn"
  | From_seq seq -> string_of_int seq
;;

let includes resume seq =
  match resume with
  | Whole_turn -> true
  | From_seq from -> seq >= from
;;

(* The projection after every entry, and the frames of the entries from
   [resume] on. *)
let fold ?base_path ~redact_text ~resume entries =
  let projection, rev_frames =
    List.fold_left
      (fun (projection, acc) (entry : Keeper_chat_event_log.journaled_event) ->
         let projection, frames =
           Projection.project
             ?base_path
             ~seq:entry.seq
             ~timestamp:entry.ts
             ~redact_text
             projection
             entry.event
         in
         let acc = if includes resume entry.seq then List.rev_append frames acc else acc in
         projection, acc)
      (Projection.initial, [])
      entries
  in
  projection, List.rev rev_frames
;;

let replay ?base_path ~redact_text ~resume entries =
  snd (fold ?base_path ~redact_text ~resume entries)
;;

let projection_before ~redact_text ~seq entries =
  List.fold_left
    (fun projection (entry : Keeper_chat_event_log.journaled_event) ->
       if entry.seq < seq then
         fst
           (Projection.project ~seq:entry.seq ~timestamp:entry.ts ~redact_text projection
              entry.event)
       else projection)
    Projection.initial entries
;;

let open_item_ends ?base_path ~redact_text ~timestamp entries =
  let projection, _ = fold ?base_path ~redact_text ~resume:Whole_turn entries in
  snd (Projection.close_open_items ~timestamp projection)
;;
