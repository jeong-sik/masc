type system_refresh = No_refresh | Observations_only | Full_system [@@deriving enumerate]
type action = Whole | Partial | Held [@@deriving enumerate]

type blocks = (Prompt_block_id.t * action) list
type t = { system_refresh : system_refresh; blocks : blocks }
type claude_mode = Start | Start_unsaved | Resume of blocks
type claude = { mode : claude_mode; compacted : bool }
type acp = Acp_start | Acp_resume of blocks

let refresh_name = function
  | No_refresh -> "none"
  | Observations_only -> "observations"
  | Full_system -> "full"
;;

let action_name = function
  | Whole -> "whole"
  | Partial -> "partial"
  | Held -> "held"
;;

let blocks_to_json blocks =
  let block (id, action) =
    `Assoc [ "id", `String (Prompt_block_id.to_string id); "action", `String (action_name action) ]
  in
  `List (List.map block blocks)
;;

let to_json { system_refresh; blocks } =
  `Assoc [ "system_refresh", `String (refresh_name system_refresh)
         ; "blocks", blocks_to_json blocks ]
;;

let resume_fields blocks = [ "mode", `String "resume"; "blocks", blocks_to_json blocks ]

let acp_to_json = function
  | Acp_start -> `Assoc [ "mode", `String "start" ]
  | Acp_resume blocks -> `Assoc (resume_fields blocks)
;;

let claude_to_json { mode; compacted } =
  let fields =
    match mode with
    | Start -> [ "mode", `String "start" ]
    | Start_unsaved -> [ "mode", `String "start_unsaved" ]
    | Resume blocks -> resume_fields blocks
  in
  `Assoc (("compacted", `Bool compacted) :: fields)
;;

open Result.Syntax
module Fields = Json_decode_fields

let choice candidates name row key =
  let* value = Fields.required_string_field row key in
  match List.find_opt (fun v -> String.equal (name v) value) candidates with
  | Some v -> Ok v
  | None -> Error ("unknown prompt delivery " ^ key)
;;

let read_blocks json =
  let rec blocks_in_order acc = function
    | [] -> Ok (List.rev acc)
    | row :: rest ->
      let* _ = Fields.object_fields ~context:"resume block" ~required:["id"; "action"] row in
      let* id = Fields.required_string_field row "id" in
      let* id = Prompt_block_id.of_string id in
      let* action = choice all_of_action action_name row "action" in
      if List.mem_assoc id acc then Error "duplicate resume block"
      else blocks_in_order ((id, action) :: acc) rest
  in
  let* blocks = Fields.required_list_field json "blocks" in
  blocks_in_order [] blocks
;;

let of_json json =
  let* _ =
    Fields.object_fields ~context:"resume delivery" ~required:["system_refresh"; "blocks"] json
  in
  let* system_refresh = choice all_of_system_refresh refresh_name json "system_refresh" in
  let+ blocks = read_blocks json in
  { system_refresh; blocks }
;;

let claude_of_json json =
  let shape extra =
    Fields.object_fields ~context:"Claude Code delivery"
      ~required:("mode" :: "compacted" :: extra) json
  in
  let* mode = Fields.required_string_field json "mode" in
  let* compacted = Fields.required_bool_field json "compacted" in
  let+ mode =
    match mode with
    | "start" | "start_unsaved" ->
      let+ _ = shape [] in
      if mode = "start" then Start else Start_unsaved
    | "resume" ->
      let* _ = shape [ "blocks" ] in
      let+ blocks = read_blocks json in
      Resume blocks
    | _ -> Error "unknown Claude Code input mode"
  in
  { mode; compacted }
;;

let acp_of_json json =
  let shape keys = Fields.object_fields ~context:"ACP delivery" ~required:keys json in
  let* mode = Fields.required_string_field json "mode" in
  match mode with
  | "start" ->
    let+ _ = shape [ "mode" ] in
    Acp_start
  | "resume" ->
    let* _ = shape [ "mode"; "blocks" ] in
    let+ blocks = read_blocks json in
    Acp_resume blocks
  | _ -> Error "unknown ACP input mode"
;;
