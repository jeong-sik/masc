module Store = Channel_gate_binding_store

type row =
  { team_id : string
  ; keeper_name : string
  }

let filename = "direct_messages.json"

(* The kind every refusal and audit line names this row by, the way a Discord
   server row is named "server". *)
let target_kind = "direct_messages"

(* ── File format ─────────────────────────────────────────────── *)

let ( let* ) = Result.bind

let exact_fields fields =
  let allowed = [ "team_id"; "keeper_name" ] in
  let rec check seen = function
    | [] -> Ok fields
    | (name, _) :: rest ->
      if List.mem name allowed && not (List.mem name seen)
      then check (name :: seen) rest
      else Error (Store.Unexpected_field name)
  in
  check [] fields
;;

let string_field fields field =
  match List.assoc_opt field fields with
  | None -> Error (Store.Missing_field field)
  | Some (`String value) ->
    let trimmed = String.trim value in
    if String.equal trimmed ""
    then Error (Store.Blank_field field)
    else if not (String.equal trimmed value)
    then Error (Store.Non_canonical_field { field; value })
    else Ok value
  | Some _ -> Error (Store.Field_not_string field)
;;

let row_of_json = function
  | `Assoc fields ->
    let* fields = exact_fields fields in
    let* team_id = string_field fields "team_id" in
    let* keeper_name = string_field fields "keeper_name" in
    Ok { team_id; keeper_name }
  | _ -> Error Store.Row_not_object
;;

let sort rows = List.sort (fun a b -> String.compare a.team_id b.team_id) rows

let find rows ~team_id =
  List.find_opt (fun row -> String.equal row.team_id team_id) rows
;;

let decode = function
  | `List items ->
    let rec loop index acc = function
      | [] -> Ok (sort acc)
      | item :: rest ->
        (match row_of_json item with
         | Error error -> Error (Store.Row_decode_failed { index; error })
         | Ok row ->
           (match find acc ~team_id:row.team_id with
            | Some _ ->
              Error (Store.Duplicate_target { kind = target_kind; id = row.team_id })
            | None -> loop (index + 1) (row :: acc) rest))
    in
    loop 0 [] items
  | _ -> Error Store.Expected_array
;;

let row_json row =
  `Assoc [ "team_id", `String row.team_id; "keeper_name", `String row.keeper_name ]
;;

let encode rows = `List (List.map row_json (sort rows))

(* ── Store ───────────────────────────────────────────────────── *)

let read store = Store.read_document_result store ~decode ~empty:[]

(* The audit keys are the channel binding's, so one audit log reads the same
   for both row kinds: a direct-messages row leaves [channel_id] empty and
   names its workspace. *)
let audit_json ~action ~row ~actor_name ~previous_keeper =
  `Assoc
    [ (* NDT-OK: audit wall-clock is operator-facing telemetry, read only
         inside the durable mutation. *)
      ( "timestamp"
      , `String (Gate_time_util.iso8601_of_unix (Unix.gettimeofday ())) )
    ; "action", `String action
    ; "target", `String target_kind
    ; "team_id", `String row.team_id
    ; "channel_id", `String ""
    ; "keeper_name", `String row.keeper_name
    ; "actor_id", `String actor_name
    ; "actor_name", `String actor_name
    ; "previous_keeper", `String previous_keeper
    ]
;;

let mutate store ~decide = Store.mutate_document store ~decode ~empty:[] ~encode ~decide

let required ~field value =
  let value = String.trim value in
  if String.equal value ""
  then Error (Store.Mutation_rejected (field ^ " is required"))
  else Ok value
;;

let bind store ~team_id ~keeper_name ~actor_name =
  let* team_id = required ~field:"team_id" team_id in
  let* keeper_name = required ~field:"keeper_name" keeper_name in
  mutate store ~decide:(fun rows ->
    let previous_keeper =
      match find rows ~team_id with
      | Some previous -> previous.keeper_name
      | None ->
        (* DET-OK: the audit wire contract writes no previous binding as an
           empty string; this does not affect the decision. *)
        ""
    in
    let row = { team_id; keeper_name } in
    let others = List.filter (fun other -> not (String.equal other.team_id team_id)) rows in
    Ok (row :: others, audit_json ~action:"bind" ~row ~actor_name ~previous_keeper, ()))
;;

let unbind store ?expected_keeper_name ~team_id ~actor_name () =
  let* team_id = required ~field:"team_id" team_id in
  mutate store ~decide:(fun rows ->
    match find rows ~team_id with
    | None -> Error "binding not found"
    | Some removed ->
      let owner_changed =
        match expected_keeper_name with
        | Some expected -> not (String.equal expected removed.keeper_name)
        | None -> false
      in
      if owner_changed
      then Error "binding changed"
      else
        Ok
          ( List.filter (fun other -> not (String.equal other.team_id team_id)) rows
          , audit_json
              ~action:"unbind"
              ~row:removed
              ~actor_name
              ~previous_keeper:removed.keeper_name
          , () ))
;;
