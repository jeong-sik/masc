type system_refresh = No_refresh | Observations_only | Full_system [@@deriving enumerate]
type action = Whole | Partial | Held [@@deriving enumerate]

type t =
  { system_refresh : system_refresh
  ; blocks : (Prompt_block_id.t * action) list
  }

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

let to_json { system_refresh; blocks } =
  let block (id, action) =
    `Assoc [ "id", `String (Prompt_block_id.to_string id); "action", `String (action_name action) ]
  in
  `Assoc [ "system_refresh", `String (refresh_name system_refresh)
         ; "blocks", `List (List.map block blocks) ]
;;

let of_json json =
  let open Result.Syntax in
  let module Fields = Json_decode_fields in
  let choice candidates name row key =
    let* value = Fields.required_string_field row key in
    match List.find_opt (fun v -> String.equal (name v) value) candidates with
    | Some v -> Ok v
    | None -> Error ("unknown prompt delivery " ^ key)
  in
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
  let* _ =
    Fields.object_fields ~context:"resume delivery" ~required:["system_refresh"; "blocks"] json
  in
  let* system_refresh = choice all_of_system_refresh refresh_name json "system_refresh" in
  let* blocks = Fields.required_list_field json "blocks" in
  let+ blocks = blocks_in_order [] blocks in
  { system_refresh; blocks }
;;
