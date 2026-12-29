type unavailable =
  | Unknown_keeper
  | Owner_unavailable
  | Store_unavailable

type presence =
  | Not_registered
  | Between_turns
  | In_turn of { age_s : int }

type queue =
  { queued_count : int
  ; oldest_queued_age_s : int option
  }

type row =
  | Available of { name : string; presence : presence; queue : queue }
  | Unavailable of { name : string; reason : unavailable }

let age_seconds ~now ~since = Float.to_int (Float.max 0.0 (now -. since))

let presence ~now ~base_path name =
  match Keeper_registry.get ~base_path name with
  | None -> Not_registered
  | Some entry ->
    (match Keeper_composite_observer.live_turn_observation entry with
     | None -> Between_turns
     | Some observation ->
       In_turn { age_s = age_seconds ~now ~since:observation.Keeper_registry.started_at })
;;

let unavailable_of_lookup : Keeper_owner_registry.lookup_error -> unavailable = function
  | Keeper_owner_registry.Owner_not_found _ -> Unknown_keeper
  | Keeper_owner_registry.Inventory_not_installed _
  | Keeper_owner_registry.Owner_unavailable _
  | Keeper_owner_registry.Owner_initialization_failed _
  | Keeper_owner_registry.Inventory_stopping -> Owner_unavailable
;;

let queue_of_projection ~now (projection : Keeper_operation_inventory.operation_projection) =
  { queued_count = projection.Keeper_operation_inventory.queued_count
  ; oldest_queued_age_s =
      Option.map
        (fun created_at -> age_seconds ~now ~since:created_at)
        projection.Keeper_operation_inventory.oldest_queued_created_at
  }
;;

let observe ~now ~base_path ~keeper_name =
  match Keeper_owner_registry.operation_projection ~base_path ~keeper_name with
  | Error lookup -> Unavailable { name = keeper_name; reason = unavailable_of_lookup lookup }
  | Ok projection when projection.Keeper_operation_inventory.store_unavailable ->
    Unavailable { name = keeper_name; reason = Store_unavailable }
  | Ok projection ->
    Available
      { name = keeper_name
      ; presence = presence ~now ~base_path keeper_name
      ; queue = queue_of_projection ~now projection
      }
;;

let unavailable_to_string = function
  | Unknown_keeper -> "unknown_keeper"
  | Owner_unavailable -> "owner_unavailable"
  | Store_unavailable -> "store_unavailable"
;;

let presence_fields = function
  | Not_registered -> [ "turn", `String "not_registered" ]
  | Between_turns -> [ "turn", `String "between_turns" ]
  | In_turn { age_s } -> [ "turn", `String "in_turn"; "turn_age_s", `Int age_s ]
;;

let row_to_json ?roster = function
  | Available { name; presence; queue } ->
    let oldest =
      match queue.oldest_queued_age_s with
      | None -> []
      | Some age_s -> [ "oldest_queued_age_s", `Int age_s ]
    in
    let status =
      match roster with
      | None -> []
      | Some read ->
        let reading =
          match presence with
          | Not_registered -> None
          | Between_turns | In_turn _ -> read name
        in
        [ "roster", Option.value reading ~default:`Null ]
    in
    `Assoc
      ([ "name", `String name ]
       @ presence_fields presence
       @ [ "queued_count", `Int queue.queued_count ]
       @ oldest @ status)
  | Unavailable { name; reason } ->
    `Assoc [ "name", `String name; "unavailable", `String (unavailable_to_string reason) ]
;;

let invalid_input detail =
  Keeper_types_profile.tool_result_error_data
    ~class_:Tool_result.Policy_rejection
    (`Assoc
       [ "error", `String Keeper_chat_public_error.(code Invalid_input)
       ; "message", `String detail
       ])
;;

let name_of_json = function
  | `String raw ->
    Keeper_id.Keeper_name.of_string raw
    |> Result.map Keeper_id.Keeper_name.to_string
    |> Result.map_error (fun detail -> Printf.sprintf "invalid Keeper name: %s" detail)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _ ->
    Error "names must hold strings"
;;

(* Apply the tool schema's bounds before doing any lookup, including on
   the Keeper dispatch path that calls this body directly. *)
let request_of_args args =
  let open Result.Syntax in
  let names items include_roster =
    let rec loop acc = function
      | [] -> Ok (List.rev acc, include_roster)
      | item :: rest ->
        let* name = name_of_json item in
        if List.mem name acc then Error "names must be distinct"
        else loop (name :: acc) rest
    in
    if items = [] || List.compare_length_with items 16 > 0 then
      Error "names must contain 1 to 16 Keeper names"
    else loop [] items
  in
  match args with
  | `Assoc [ "names", `List items ] ->
      names items Tool_defaults.Masc_keeper_delegate_targets.include_roster.default
  | `Assoc [ "names", `List items; "include_roster", `Bool flag ]
  | `Assoc [ "include_roster", `Bool flag; "names", `List items ] -> names items flag
  | _ -> Error "expected names and optionally a boolean include_roster"
;;

let body ~(config : Workspace.config) ~read_roster args =
  match request_of_args args with
  | Error detail -> invalid_input detail
  | Ok (names, include_roster) ->
    let now = Time_compat.now () in
    (* Capture the existing queue and turn facts before the optional reads
       of persisted metadata can yield or take time. *)
    let rows = List.map (fun keeper_name ->
        observe ~now ~base_path:config.Workspace.base_path ~keeper_name) names in
    let roster = if include_roster then Some read_roster else None in
    let rows = List.map (row_to_json ?roster) rows in
    Keeper_types_profile.tool_result_ok_data (`Assoc [ "targets", `List rows ])
;;
