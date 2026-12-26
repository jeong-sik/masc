module Store = Channel_gate_binding_store

type target =
  | Channel of string
  | Server of string

type unmentioned =
  | Ignore
  | Passive
  | Wake

type stance =
  { trigger : Discord_gateway_state.trigger_policy option
  ; unmentioned : unmentioned
  }

type row =
  { target : target
  ; keeper_name : string
  ; stance : stance
  }

let default_stance = { trigger = None; unmentioned = Passive }

let target_kind = function
  | Channel _ -> "channel"
  | Server _ -> "server"
;;

let target_id = function
  | Channel id | Server id -> id
;;

let validate_bind_target target =
  if Discord_wire.Snowflake.is_valid (target_id target)
  then Ok ()
  else Error (target_kind target ^ " ID must be a Discord snowflake")
;;

let equal_target a b =
  match a, b with
  | Channel a, Channel b | Server a, Server b -> String.equal a b
  | Channel _, Server _ | Server _, Channel _ -> false
;;

let compare_target a b =
  match a, b with
  | Channel a, Channel b | Server a, Server b -> String.compare a b
  | Channel _, Server _ -> -1
  | Server _, Channel _ -> 1
;;

let unmentioned_to_string = function
  | Ignore -> "ignore"
  | Passive -> "passive"
  | Wake -> "wake"
;;

let unmentioned_of_string = function
  | "ignore" -> Some Ignore
  | "passive" -> Some Passive
  | "wake" -> Some Wake
  | _ -> None
;;

let channel_bindings rows =
  List.filter_map
    (fun row ->
       match row.target with
       | Channel channel_id ->
         Some ({ channel_id; keeper_name = row.keeper_name } : Store.binding)
       | Server _ -> None)
    rows
;;

(* ── File format ─────────────────────────────────────────────── *)

open Result.Syntax

let exact_fields ~allowed fields =
  let rec check seen = function
    | [] -> Ok fields
    | (name, _) :: rest ->
      if List.mem name allowed && not (List.mem name seen)
      then check (name :: seen) rest
      else Error (Store.Unexpected_field name)
  in
  check [] fields
;;

let canonical_string ~field = function
  | `String value ->
    let trimmed = String.trim value in
    if String.equal trimmed ""
    then Error (Store.Blank_field field)
    else if not (String.equal trimmed value)
    then Error (Store.Non_canonical_field { field; value })
    else Ok value
  | _ -> Error (Store.Field_not_string field)
;;

let required fields name =
  match List.assoc_opt name fields with
  | Some value -> Ok value
  | None -> Error (Store.Missing_field name)
;;

let string_field fields name =
  let* value = required fields name in
  canonical_string ~field:name value
;;

let target_of_json = function
  | `Assoc fields ->
    let* fields = exact_fields ~allowed:[ "kind"; "id" ] fields in
    let* kind = string_field fields "kind" in
    let* id = string_field fields "id" in
    (match kind with
     | "channel" -> Ok (Channel id)
     | "server" -> Ok (Server id)
     | value -> Error (Store.Unknown_value { field = "kind"; value }))
  | _ -> Error (Store.Field_not_object "target")
;;

let trigger_of_fields fields =
  match List.assoc_opt "trigger" fields with
  | None -> Ok None
  | Some value ->
    let* value = canonical_string ~field:"trigger" value in
    (match Discord_gateway_state.parse_stored_trigger_policy value with
     | Ok policy -> Ok (Some policy)
     | Error _ -> Error (Store.Unknown_value { field = "trigger"; value }))
;;

let row_of_json = function
  | `Assoc fields ->
    let* fields =
      exact_fields ~allowed:[ "target"; "keeper_name"; "trigger"; "unmentioned" ] fields
    in
    let* target_json = required fields "target" in
    let* target = target_of_json target_json in
    let* keeper_name = string_field fields "keeper_name" in
    let* trigger = trigger_of_fields fields in
    let* unmentioned = string_field fields "unmentioned" in
    let* unmentioned =
      match unmentioned_of_string unmentioned with
      | Some unmentioned -> Ok unmentioned
      | None -> Error (Store.Unknown_value { field = "unmentioned"; value = unmentioned })
    in
    Ok { target; keeper_name; stance = { trigger; unmentioned } }
  | _ -> Error Store.Row_not_object
;;

let sort rows = List.sort (fun a b -> compare_target a.target b.target) rows

let decode = function
  | `List items ->
    let rec loop index acc = function
      | [] -> Ok (sort acc)
      | item :: rest ->
        (match row_of_json item with
         | Error error -> Error (Store.Row_decode_failed { index; error })
         | Ok row ->
           if List.exists (fun other -> equal_target other.target row.target) acc
           then
             Error
               (Store.Duplicate_target
                  { kind = target_kind row.target; id = target_id row.target })
           else loop (index + 1) (row :: acc) rest)
    in
    loop 0 [] items
  | _ -> Error Store.Expected_array
;;

let trigger_fields = function
  | None -> []
  | Some policy ->
    [ "trigger", `String (Discord_gateway_state.trigger_policy_to_string policy) ]
;;

let row_json row =
  `Assoc
    ([ ( "target"
       , `Assoc
           [ "kind", `String (target_kind row.target)
           ; "id", `String (target_id row.target)
           ] )
     ; "keeper_name", `String row.keeper_name
     ]
     @ trigger_fields row.stance.trigger
     @ [ "unmentioned", `String (unmentioned_to_string row.stance.unmentioned) ])
;;

let encode rows = `List (List.map row_json (sort rows))

(* ── Resolution ──────────────────────────────────────────────── *)

type matched_by =
  | Exact
  | Parent
  | Server_binding

let matched_by_to_string = function
  | Exact -> "channel"
  | Parent -> "thread_parent"
  | Server_binding -> "server"
;;

let resolve rows ~channel_id ~parent_channel_id ~guild_id =
  let find target matched_by =
    List.find_opt (fun row -> equal_target row.target target) rows
    |> Option.map (fun row -> row, matched_by)
  in
  let first_of candidates =
    List.find_map
      (fun candidate ->
         Option.bind candidate (fun (target, matched_by) -> find target matched_by))
      candidates
  in
  first_of
    [ Some (Channel channel_id, Exact)
    ; Option.map (fun parent -> Channel parent, Parent) parent_channel_id
    ; Option.map (fun guild -> Server guild, Server_binding) guild_id
    ]
;;

(* ── Store ───────────────────────────────────────────────────── *)

let read store = Store.read_document_result store ~decode ~empty:[]

(* The audit keys are the shared ones, so both row kinds read the same way: a
   server row leaves [channel_id] empty and a channel row [guild_id]. *)
let audit_json ~action ~row ~actor_name ~previous_keeper =
  let guild_id, channel_id =
    match row.target with
    | Channel channel_id -> "", channel_id
    | Server guild_id -> guild_id, ""
  in
  `Assoc
    ([ (* NDT-OK: audit wall-clock is operator-facing telemetry, read only
          inside the durable mutation. *)
       ( "timestamp"
       , `String (Gate_time_util.iso8601_of_unix (Unix.gettimeofday ())) )
     ; "action", `String action
     ; "guild_id", `String guild_id
     ; "channel_id", `String channel_id
     ; "keeper_name", `String row.keeper_name
     ; "actor_id", `String actor_name
     ; "actor_name", `String actor_name
     ; "previous_keeper", `String previous_keeper
     ]
     @ trigger_fields row.stance.trigger
     @ [ "unmentioned", `String (unmentioned_to_string row.stance.unmentioned) ])
;;

let mutate ?still store ~decide =
  Store.mutate_document ?still store ~decode ~empty:[] ~encode ~decide

let normalize_target target =
  let id = String.trim (target_id target) in
  if String.equal id ""
  then Error (Store.Mutation_refused (Invalid_binding (target_kind target ^ "_id is required")))
  else
    Ok
      (match target with
       | Channel _ -> Channel id
       | Server _ -> Server id)
;;

let bind ?still store ~target ~keeper_name ~stance ~actor_name =
  let* target = normalize_target target in
  let reject detail = Store.Mutation_refused (Invalid_binding detail) in
  let* () = validate_bind_target target |> Result.map_error reject in
  let* () =
    match stance.trigger with
    | None -> Ok ()
    | Some policy ->
      Discord_gateway_state.validate_trigger_policy policy |> Result.map_error reject
  in
  let keeper_name = String.trim keeper_name in
  if String.equal keeper_name ""
  then Error (reject "keeper_name is required")
  else (
    let still =
      Option.map
        (fun still rows -> still (List.find_opt (fun row -> equal_target row.target target) rows))
        still
    in
    mutate ?still store ~decide:(fun rows ->
      let same, others =
        List.partition (fun row -> equal_target row.target target) rows
      in
      let previous_keeper =
        match same with
        | previous :: _ -> previous.keeper_name
        | [] ->
          (* DET-OK: the audit wire contract writes no previous binding as an
             empty string; this does not affect the decision. *)
          ""
      in
      let row = { target; keeper_name; stance } in
      let audit = audit_json ~action:"bind" ~row ~actor_name ~previous_keeper in
      Ok (row :: others, audit, ())))
;;

let unbind store ?expected_keeper_name ~target ~actor_name () =
  let* target = normalize_target target in
  mutate store ~decide:(fun rows ->
    match List.partition (fun row -> equal_target row.target target) rows with
    | [], _ -> Error Store.Binding_missing
    | removed :: _, others ->
      let owner_changed =
        match expected_keeper_name with
        | Some expected -> not (String.equal expected removed.keeper_name)
        | None -> false
      in
      if owner_changed
      then Error Store.Binding_owner_changed
      else
        Ok
          ( others
          , audit_json
              ~action:"unbind"
              ~row:removed
              ~actor_name
              ~previous_keeper:removed.keeper_name
          , () ))
;;
