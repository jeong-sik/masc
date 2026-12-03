module Digest = Agent_core.Checkpoint_objects
module Log_id = Keeper_turn_log.Log_id
open Keeper_memory_os_types

type read_range = Through_line of int | Single_line of int

type action =
  | Direct
  | Read of
      { slot : string
      ; turn_log : Log_id.t
      ; range : read_range option
      }
  | Make_room of string
  | Synthesize of string
  | Adopt
  | Skip
  | Checkpoint

type removal = Removed | Revised_into of string | Merged_into of string

type commit =
  { seq : int
  ; at : float
  ; basis : Digest.digest
  ; after : Digest.digest
  ; revision : int
  ; action : action
  ; added : fact list
  ; removed : (string * removal) list
  ; touched : string list
  ; sources : (string * int list) list
  }

type t = Started of { snapshot : Digest.digest; revision : int } | Committed of commit

let action_of_commit (commit : Librarian_log.commit) =
  match commit.cause with
  | Direct _ -> Direct
  | Read { shown; slot; _ } ->
    let range =
      match commit.covers_through, shown with
      | Before_first, _ -> None
      | Through { line; _ }, With_memory -> Some (Through_line line)
      | Through { line; _ }, Item_alone _ -> Some (Single_line line)
    in
    Read { slot; turn_log = commit.turn_log; range }
  | Make_room { slot; _ } -> Make_room slot
  | Molt_and_synthesize { slot; _ } -> Synthesize slot
  | Adopt _ -> Adopt
  | Skip _ -> Skip
  | Checkpoint _ -> Checkpoint
;;

let removal_of_effect (removal : Librarian_effects.removal) =
  match removal with
  | Revised_into into | Superseded_by into ->
    if is_ordinary_memory_id into then Revised_into into else Removed
  | Merged_into into ->
    if is_ordinary_memory_id into then Merged_into into else Removed
  | Dropped _ | Retracted _ | Support_lost _ | Molted _ -> Removed
;;

let has_source_range = function
  | Read { range = Some _; _ } -> true
  | Read { range = None; _ } | Direct | Make_room _ | Synthesize _ | Adopt | Skip | Checkpoint ->
    false
;;

let of_log (row : Librarian_log.line) =
  match row with
  | Started { snapshot; revision; _ } -> Started { snapshot; revision }
  | Committed commit ->
    let action = action_of_commit commit in
    let effects = Librarian_effects.ordinary_projection commit.effects in
    Committed
      { seq = commit.seq
      ; at = commit.at
      ; basis = commit.basis
      ; after = commit.after
      ; revision = commit.revision
      ; action
      ; added = effects.added
      ; removed = List.map (fun (fact, reason) -> memory_id fact, removal_of_effect reason) effects.removed
      ; touched = effects.touched
      ; sources = if has_source_range action then effects.sources else []
      }
;;

let json_int value = `Int value
let json_string value = `String value
let json_list encode values = `List (List.map encode values)
let json_digest (digest : Digest.digest) = `String (digest :> string)

let json_range = function
  | None -> `Null
  | Some (Through_line line) -> `List [ `String "through_line"; `Int line ]
  | Some (Single_line line) -> `List [ `String "single_line"; `Int line ]
;;

let json_action = function
  | Direct -> `String "direct"
  | Read { slot; turn_log; range } ->
    `List [ `String "read"; `String slot; `String (Log_id.to_string turn_log); json_range range ]
  | Make_room slot -> `List [ `String "make_room"; `String slot ]
  | Synthesize slot -> `List [ `String "synthesize"; `String slot ]
  | Adopt -> `String "adopt"
  | Skip -> `String "skip"
  | Checkpoint -> `String "checkpoint"
;;

let json_removal = function
  | Removed -> `String "removed"
  | Revised_into into -> `List [ `String "revised_into"; `String into ]
  | Merged_into into -> `List [ `String "merged_into"; `String into ]
;;

let to_json = function
  | Started { snapshot; revision } ->
    `Assoc [ "kind", `String "started"; "snapshot", json_digest snapshot; "revision", `Int revision ]
  | Committed commit ->
    `Assoc
      [ "kind", `String "committed"
      ; "seq", `Int commit.seq
      ; "at", `Float commit.at
      ; "basis", json_digest commit.basis
      ; "after", json_digest commit.after
      ; "revision", `Int commit.revision
      ; "action", json_action commit.action
      ; "added", json_list fact_to_json commit.added
      ; "removed", json_list (fun (id, reason) -> `List [ `String id; json_removal reason ]) commit.removed
      ; "touched", json_list json_string commit.touched
      ; "sources", json_list (fun (id, lines) -> `List [ `String id; json_list json_int lines ]) commit.sources
      ]
;;

let ( let* ) = Result.bind

let offset_of_json = function
  | `Int line -> if line >= 0 then Ok line else wire_here Negative
  | _ -> wire_here Expected_int
;;

let ordinary_id_of_json = function
  | `String id -> if is_ordinary_memory_id id then Ok id else wire_here (Not_a_memory_id id)
  | _ -> wire_here Expected_string
;;

let ordinary_fact_of_json json =
  let* fact = fact_of_json json in
  if is_ordinary fact then Ok fact else wire_here (Not_a_memory_id (memory_id fact))
;;

let map_list decode values =
  let rec loop index acc = function
    | [] -> Ok (List.rev acc)
    | value :: rest ->
      let* item = wire_at (Wire_index index) (decode value) in
      loop (index + 1) (item :: acc) rest
  in
  loop 0 [] values
;;

let list_field name decode fields =
  let* values = wire_list_field name fields in
  wire_at (Wire_field name) (map_list decode values)
;;

let digest_field name fields =
  let* text = wire_string_field name fields in
  match Digest.digest_of_hex text with
  | Ok digest -> Ok digest
  | Error (_ : string) -> wire_fail [ Wire_field name ] (Unknown_token text)
;;

let range_of_json = function
  | `Null -> Ok None
  | `List [ `String "through_line"; line ] ->
    let* offset = wire_at (Wire_index 1) (offset_of_json line) in
    Ok (Some (Through_line offset))
  | `List [ `String "single_line"; line ] ->
    let* offset = wire_at (Wire_index 1) (offset_of_json line) in
    Ok (Some (Single_line offset))
  | _ -> wire_here (Unknown_token "expected a read range")
;;

let action_of_json = function
  | `String "direct" -> Ok Direct
  | `List [ `String "read"; `String slot; `String log_id; raw_range ] ->
    let* turn_log =
      match Log_id.of_string log_id with
      | Some id -> Ok id
      | None -> wire_fail [ Wire_index 2 ] (Unknown_token log_id)
    in
    let* range = wire_at (Wire_index 3) (range_of_json raw_range) in
    Ok (Read { slot; turn_log; range })
  | `List [ `String "make_room"; `String slot ] -> Ok (Make_room slot)
  | `List [ `String "synthesize"; `String slot ] -> Ok (Synthesize slot)
  | `String "adopt" -> Ok Adopt
  | `String "skip" -> Ok Skip
  | `String "checkpoint" -> Ok Checkpoint
  | _ -> wire_here (Unknown_token "expected a formation action")
;;

let removal_of_json = function
  | `String "removed" -> Ok Removed
  | `List [ `String "revised_into"; into ] ->
    let* id = wire_at (Wire_index 1) (ordinary_id_of_json into) in
    Ok (Revised_into id)
  | `List [ `String "merged_into"; into ] ->
    let* id = wire_at (Wire_index 1) (ordinary_id_of_json into) in
    Ok (Merged_into id)
  | _ -> wire_here (Unknown_token "expected a formation removal")
;;

let removed_of_json = function
  | `List [ id; reason ] ->
    let* id = wire_at (Wire_index 0) (ordinary_id_of_json id) in
    let* reason = wire_at (Wire_index 1) (removal_of_json reason) in
    Ok (id, reason)
  | _ -> wire_here Expected_array
;;

let source_of_json = function
  | `List [ id; `List raw_lines ] ->
    let* id = wire_at (Wire_index 0) (ordinary_id_of_json id) in
    let* lines = wire_at (Wire_index 1) (map_list offset_of_json raw_lines) in
    Ok (id, lines)
  | _ -> wire_here Expected_array
;;

let revision_field fields =
  let* value = wire_int_field "revision" fields in
  if value < 0 then wire_fail [ Wire_field "revision" ] Negative else Ok value
;;

let of_json = function
  | `Assoc fields ->
    let* kind = wire_string_field "kind" fields in
    (match kind with
     | "started" ->
       let* () = exact_field_names_result [ "kind"; "snapshot"; "revision" ] fields in
       let* snapshot = digest_field "snapshot" fields in
       let* revision = revision_field fields in
       Ok (Started { snapshot; revision })
     | "committed" ->
       let* () = exact_field_names_result
           [ "kind"; "seq"; "at"; "basis"; "after"; "revision"; "action"
           ; "added"; "removed"; "touched"; "sources" ] fields in
       let* seq = wire_int_field "seq" fields in
       let* at = wire_number_field "at" fields in
       let* basis = digest_field "basis" fields in
       let* after = digest_field "after" fields in
       let* revision = revision_field fields in
       let* raw_action = wire_json_field "action" fields in
       let* action = wire_at (Wire_field "action") (action_of_json raw_action) in
       let* added = list_field "added" ordinary_fact_of_json fields in
       let* removed = list_field "removed" removed_of_json fields in
       let* touched = list_field "touched" ordinary_id_of_json fields in
       let* sources = list_field "sources" source_of_json fields in
       if seq <= 0 then wire_fail [ Wire_field "seq" ] Not_positive
       else if not (Float.is_finite at) then wire_fail [ Wire_field "at" ] Not_finite
       else if sources <> [] && not (has_source_range action)
       then wire_fail [ Wire_field "sources" ] (Unknown_token "sources require a read range")
       else Ok (Committed { seq; at; basis; after; revision; action; added; removed; touched; sources })
     | _ -> wire_fail [ Wire_field "kind" ] (Unknown_token kind))
  | _ -> wire_here Expected_object
;;
