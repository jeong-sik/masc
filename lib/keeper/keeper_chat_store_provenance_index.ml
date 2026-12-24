open Keeper_chat_store_row_codec
open Keeper_chat_store_delivery_rules

module Role = Keeper_chat_types.Role

type indexed_row = { row_id : string; role : Role.t }

type line_provenance =
  | No_provenance
  | Valid_provenance of
      Keeper_chat_delivery_identity.delivery_provenance * indexed_row
  | Poisoned_delivery_key of
      Keeper_chat_delivery_identity.delivery_key * string

(* A user row's id and the sha256 of its content as the line holds it. *)
type user_line =
  { user_row_id : string
  ; user_content_sha256 : string
  }

type scanned_provenance =
  { line_provenance : line_provenance
  ; user_line : user_line option
  }

let content_sha256 content = Agent_core_sha256.(digest_string content |> to_hex)

(* [None] for a row of another role, and for a row no id can address. *)
let user_line_of_fields fields =
  match
    List.assoc_opt "role" fields, List.assoc_opt "id" fields, List.assoc_opt "content" fields
  with
  | Some (`String label), Some (`String row_id), Some (`String content)
    when String.trim row_id <> "" ->
    (match Keeper_chat_types.Role.of_label label with
     | Some Keeper_chat_types.Role.User ->
       Some { user_row_id = row_id; user_content_sha256 = content_sha256 content }
     | Some (Assistant | System | Tool | Request_failure) | None -> None)
  | _ -> None
;;

let provenance_of_line ~line_number line =
  let fail detail = Error (Printf.sprintf
    "keeper chat provenance decode failed at line %d: %s" line_number detail) in
  try
    match Yojson.Safe.from_string line with
    | `Assoc fields ->
      let open Result.Syntax in
      let* () = match validate_row_fields fields with
        | Ok () -> Ok () | Error detail -> fail detail in
      let* line_provenance =
        match Keeper_chat_delivery_identity.delivery_provenance_of_fields fields with
        | Error detail -> fail detail
        | Ok None -> Ok No_provenance
        | Ok (Some provenance) ->
          (match validate_delivery_fields ~provenance fields with
           | Error detail -> Ok (Poisoned_delivery_key (provenance.delivery_key, detail))
           | Ok () ->
             let role =
               match List.assoc_opt "role" fields with
               | Some (`String label) -> Role.of_label label
               | Some _ | None -> None
             in
             match List.assoc_opt "id" fields, role with
             | Some (`String row_id), Some role when String.trim row_id <> "" ->
               Ok (Valid_provenance (provenance, { row_id; role }))
             | _, None -> fail "provenance row requires a recognized role"
             | _, Some _ -> fail "provenance row requires a nonblank id")
      in
      Ok { line_provenance; user_line = user_line_of_fields fields }
    | _ -> fail "row must be a JSON object"
  with Yojson.Json_error detail -> fail detail
;;

type indexed_provenance =
  | Unique_provenance of indexed_row
  | Duplicate_provenance

type indexed_tool_ordinal =
  | Unique_tool_ordinal of
      Keeper_chat_delivery_identity.transcript_slot * string
  | Duplicate_tool_ordinal

type execution_owner =
  { delivery_key : Keeper_chat_delivery_identity.delivery_key
  ; ordinal : int
  }

type indexed_execution =
  | Unique_execution of execution_owner
  | Reused_execution

type indexed_autonomous_inputs =
  | Tools_without_input_binding
  | Bound_inputs of Keeper_chat_delivery_identity.approval_input_binding list
  | Conflicting_input_bindings

type user_row_delivery =
  | Accepted_for of Keeper_chat_delivery_identity.delivery_key
  | No_accepted_delivery

type user_row =
  { delivery : user_row_delivery
  ; content_sha256 : string
  }

(* A user row by its row id. Row ids are minted once per row, so a second
   user row with the same id is a corruption, kept so the lookup can refuse
   it, as is a user row whose line poisons its delivery key. *)
type indexed_user_row =
  | Indexed_user_row of user_row
  | Poisoned_user_row of string
  | Duplicate_user_row

type ('key, 'value) table =
  { find : 'key -> ('value option, string) result
  ; replace : 'key -> 'value -> (unit, string) result
  }

(* The six tables the folding rules below write and the lookups read. The
   rules see only [find] and [replace], so the same rules fold rows into
   tables in memory and into the tables of a file beside the transcript. *)
type provenance_index =
  { valid : (Keeper_chat_delivery_identity.delivery_provenance, indexed_provenance) table
  ; poisoned_delivery_keys : (Keeper_chat_delivery_identity.delivery_key, string) table
  ; tool_ordinals :
      (Keeper_chat_delivery_identity.delivery_key * int, indexed_tool_ordinal) table
  ; executions : (Ids.Execution_id.t, indexed_execution) table
  ; autonomous_inputs :
      (Keeper_chat_delivery_identity.delivery_key, indexed_autonomous_inputs) table
  ; user_rows : (string, indexed_user_row) table
  }

let provenance_index_of_tables
      ~valid
      ~poisoned_delivery_keys
      ~tool_ordinals
      ~executions
      ~autonomous_inputs
      ~user_rows
  =
  { valid; poisoned_delivery_keys; tool_ordinals; executions; autonomous_inputs; user_rows }
;;

module Provenance_key = struct
  type t = Keeper_chat_delivery_identity.delivery_provenance

  let equal = Keeper_chat_delivery_identity.delivery_provenance_equal
  let hash = Hashtbl.hash
end

module Delivery_key = struct
  type t = Keeper_chat_delivery_identity.delivery_key

  let equal = Keeper_chat_delivery_identity.delivery_key_equal
  let hash = Hashtbl.hash
end

module Tool_ordinal = struct
  type t = Keeper_chat_delivery_identity.delivery_key * int

  let equal (left_key, left_ordinal) (right_key, right_ordinal) =
    Keeper_chat_delivery_identity.delivery_key_equal left_key right_key
    && Int.equal left_ordinal right_ordinal
  ;;

  let hash = Hashtbl.hash
end

module Execution_id_key = struct
  type t = Ids.Execution_id.t

  let equal = Ids.Execution_id.equal
  let hash = Hashtbl.hash
end

let table_in_memory (type key) (module Key : Hashtbl.HashedType with type t = key) =
  let module Table = Hashtbl.Make (Key) in
  let table = Table.create 16 in
  { find = (fun key -> Ok (Table.find_opt table key))
  ; replace = (fun key value -> Ok (Table.replace table key value))
  }
;;

let empty_provenance_index () =
  { valid = table_in_memory (module Provenance_key)
  ; poisoned_delivery_keys = table_in_memory (module Delivery_key)
  ; tool_ordinals = table_in_memory (module Tool_ordinal)
  ; executions = table_in_memory (module Execution_id_key)
  ; autonomous_inputs = table_in_memory (module Delivery_key)
  ; user_rows = table_in_memory (module String)
  }
;;

open Result.Syntax

let poison_delivery_key index delivery_key detail =
  index.poisoned_delivery_keys.replace delivery_key detail
;;

let execution_owner_matches owner ~delivery_key ~ordinal =
  Keeper_chat_delivery_identity.delivery_key_equal owner.delivery_key delivery_key
  && Int.equal owner.ordinal ordinal
;;

let register_execution_identity index ~delivery_key ~ordinal execution_id =
  let* existing = index.executions.find execution_id in
  match existing with
  | None ->
    index.executions.replace execution_id (Unique_execution { delivery_key; ordinal })
  | Some (Unique_execution owner)
    when execution_owner_matches owner ~delivery_key ~ordinal ->
    Ok ()
  | Some (Unique_execution owner) ->
    let detail =
      "canonical Keeper execution_id is reused by a different delivery or tool ordinal"
    in
    let* () = poison_delivery_key index owner.delivery_key detail in
    let* () = poison_delivery_key index delivery_key detail in
    index.executions.replace execution_id Reused_execution
  | Some Reused_execution ->
    poison_delivery_key index delivery_key
      "canonical Keeper execution_id is already reused by multiple deliveries or tool ordinals"
;;

let register_autonomous_inputs index provenance =
  match provenance.Keeper_chat_delivery_identity.delivery_key with
  | Keeper_chat_delivery_identity.Autonomous_turn _ ->
    let key = provenance.delivery_key in
    (match provenance.transcript_slot with
     | Keeper_chat_delivery_identity.Autonomous_input_binding inputs ->
       let* existing = index.autonomous_inputs.find key in
       (match existing with
        | None | Some Tools_without_input_binding ->
          index.autonomous_inputs.replace key (Bound_inputs inputs)
        | Some (Bound_inputs _ | Conflicting_input_bindings) ->
          let* () = index.autonomous_inputs.replace key Conflicting_input_bindings in
          poison_delivery_key index key "duplicate autonomous input binding rows")
     | Keeper_chat_delivery_identity.Tool_call _ | Tool_delivery _ ->
       let* existing = index.autonomous_inputs.find key in
       (match existing with
        | None -> index.autonomous_inputs.replace key Tools_without_input_binding
        | Some (Tools_without_input_binding | Bound_inputs _ | Conflicting_input_bindings) ->
          Ok ())
     | Keeper_chat_delivery_identity.Accepted_user | Terminal_result | Settled_failure
     | Approval_request | Approval_resolution | Approval_replay | Approval_replay_correction
     | Approval_continuation -> Ok ())
  | Keeper_chat_delivery_identity.Operation _ | Operation_checkpoint _ | Operation_native _
  | Workspace_message _ | Connector_message _ | Approval_lifecycle _
  | Operator_reply _ -> Ok ()
;;

let add_provenance index (provenance, row) =
  let* () = register_autonomous_inputs index provenance in
  let* existing = index.valid.find provenance in
  let* () =
    match existing with
    | None -> index.valid.replace provenance (Unique_provenance row)
    | Some (Unique_provenance _ | Duplicate_provenance) ->
      let* () = index.valid.replace provenance Duplicate_provenance in
      poison_delivery_key index provenance.delivery_key
        "duplicate Keeper chat delivery provenance rows"
  in
  let ordinal =
    match provenance.Keeper_chat_delivery_identity.transcript_slot with
    | Keeper_chat_delivery_identity.Tool_call { ordinal; _ }
    | Keeper_chat_delivery_identity.Tool_delivery { ordinal } -> Some ordinal
    | Keeper_chat_delivery_identity.Accepted_user
    | Keeper_chat_delivery_identity.Terminal_result
    | Keeper_chat_delivery_identity.Settled_failure
    | Keeper_chat_delivery_identity.Approval_request
    | Keeper_chat_delivery_identity.Approval_resolution
    | Keeper_chat_delivery_identity.Approval_replay
    | Keeper_chat_delivery_identity.Approval_replay_correction
    | Keeper_chat_delivery_identity.Approval_continuation
    | Keeper_chat_delivery_identity.Autonomous_input_binding _ -> None
  in
  let* () =
    match ordinal with
    | None -> Ok ()
    | Some ordinal ->
      let key = provenance.delivery_key, ordinal in
      let* existing = index.tool_ordinals.find key in
      (match existing with
       | None ->
         index.tool_ordinals.replace
           key
           (Unique_tool_ordinal (provenance.transcript_slot, row.row_id))
       | Some (Unique_tool_ordinal _ | Duplicate_tool_ordinal) ->
         let* () = index.tool_ordinals.replace key Duplicate_tool_ordinal in
         poison_delivery_key index provenance.delivery_key
           "duplicate Keeper chat tool ordinal rows")
  in
  match provenance.transcript_slot with
  | Keeper_chat_delivery_identity.Tool_call { execution_id; ordinal } ->
    register_execution_identity index ~delivery_key:provenance.delivery_key
      ~ordinal execution_id
  | Keeper_chat_delivery_identity.Accepted_user
  | Keeper_chat_delivery_identity.Tool_delivery _
  | Keeper_chat_delivery_identity.Terminal_result
  | Keeper_chat_delivery_identity.Settled_failure
  | Keeper_chat_delivery_identity.Approval_request
  | Keeper_chat_delivery_identity.Approval_resolution
  | Keeper_chat_delivery_identity.Approval_replay
  | Keeper_chat_delivery_identity.Approval_replay_correction
  | Keeper_chat_delivery_identity.Approval_continuation
  | Keeper_chat_delivery_identity.Autonomous_input_binding _ -> Ok ()
;;

(* A user row in the accepted-user slot belongs to its delivery; one with no
   provenance belongs to none a re-send can join. A user row in any other
   slot is refused: the scan already poisons its key
   ([Keeper_chat_store_delivery_rules.validate_delivery_role]), so this arm
   only keeps that answer if the rule moves. *)
let indexed_user_row line_provenance { user_row_id = _; user_content_sha256 } =
  let row delivery = Indexed_user_row { delivery; content_sha256 = user_content_sha256 } in
  match line_provenance with
  | Valid_provenance
      ( { Keeper_chat_delivery_identity.delivery_key
        ; transcript_slot = Keeper_chat_delivery_identity.Accepted_user
        }
      , _ ) -> row (Accepted_for delivery_key)
  | Valid_provenance
      ( { Keeper_chat_delivery_identity.transcript_slot =
            ( Keeper_chat_delivery_identity.Tool_call _ | Tool_delivery _ | Terminal_result
            | Settled_failure | Approval_request | Approval_resolution | Approval_replay
            | Approval_replay_correction | Approval_continuation | Autonomous_input_binding _ )
        ; _
        }
      , _ ) -> Poisoned_user_row "a user row outside the accepted-user slot"
  | No_provenance -> row No_accepted_delivery
  | Poisoned_delivery_key (_, detail) -> Poisoned_user_row detail
;;

let add_user_line index line_provenance user_line =
  let entry = indexed_user_row line_provenance user_line in
  let* existing = index.user_rows.find user_line.user_row_id in
  match existing with
  | None -> index.user_rows.replace user_line.user_row_id entry
  | Some (Indexed_user_row _ | Poisoned_user_row _ | Duplicate_user_row) ->
    index.user_rows.replace user_line.user_row_id Duplicate_user_row
;;

let add_scanned_provenance index { line_provenance; user_line } =
  let* () =
    match line_provenance with
    | No_provenance -> Ok ()
    | Valid_provenance (provenance, row) -> add_provenance index (provenance, row)
    | Poisoned_delivery_key (delivery_key, detail) ->
      index.poisoned_delivery_keys.replace delivery_key detail
  in
  match user_line with
  | None -> Ok ()
  | Some user_line -> add_user_line index line_provenance user_line
;;

let add_scanned_provenances index scanned =
  List.fold_left
    (fun added row -> Result.bind added (fun () -> add_scanned_provenance index row))
    (Ok ())
    scanned
;;

type scanned_rows =
  { scanned : scanned_provenance list
  ; newlines : int
  }

(* Nothing is added to an index here: a row that cannot be read leaves every
   index as it was, and the rows before it are not half in one. *)
let scan_transcript_rows ~first_line text =
  let lines = String.split_on_char '\n' text in
  let rec scan line_number scanned = function
    | [] -> Ok { scanned = List.rev scanned; newlines = List.length lines - 1 }
    | "" :: rest -> scan (line_number + 1) scanned rest
    | line :: rest ->
      (match provenance_of_line ~line_number line with
       | Error detail -> Error detail
       | Ok row -> scan (line_number + 1) (row :: scanned) rest)
  in
  scan first_line [] lines
;;

(* Why every delivery to [delivery_key] is refused, when it is.

   An autonomous turn whose tool rows have no input binding row is refused for
   that reason while the binding row is absent, and a binding row that a later
   append adds ends the refusal. So the reason is read from
   [autonomous_inputs] at each lookup and is not stored in
   [poisoned_delivery_keys], where it would stay after the binding row
   arrives. When the key also has a stored reason, this one is the answer. *)
let quarantine_of index delivery_key =
  let* inputs = index.autonomous_inputs.find delivery_key in
  match inputs with
  | Some Tools_without_input_binding -> Ok (Some "autonomous tool rows have no input binding")
  | Some (Bound_inputs _ | Conflicting_input_bindings) | None ->
    index.poisoned_delivery_keys.find delivery_key
;;

let validate_indexed_autonomous_inputs index ~delivery_key inputs =
  let* () = Keeper_chat_delivery_identity.validate_approval_input_bindings inputs in
  match delivery_key with
  | Keeper_chat_delivery_identity.Autonomous_turn _ ->
    let* quarantine = quarantine_of index delivery_key in
    (match quarantine with
     | Some detail -> Error ("autonomous input binding is quarantined: " ^ detail)
     | None ->
       let* existing = index.autonomous_inputs.find delivery_key in
       match existing with
       | None -> Ok ()
       | Some (Bound_inputs existing) ->
         if Keeper_chat_delivery_identity.approval_input_bindings_equal existing inputs
         then Ok () else Error "autonomous turn has a different ordered approval input binding"
       | Some Tools_without_input_binding -> Error "autonomous tool rows have no input binding"
       | Some Conflicting_input_bindings -> Error "autonomous turn has conflicting input bindings")
  | Keeper_chat_delivery_identity.Operation _ | Operation_checkpoint _ | Operation_native _
  | Workspace_message _ | Connector_message _ | Approval_lifecycle _
  | Operator_reply _ ->
    Error "approval input binding requires an autonomous turn owner"
;;

(* The read every append-once delivery runs on the rows it has not read yet. A
   row this reads as an error refuses every later delivery to the keeper, so
   the deploy preflight asks the same question of a transcript on disk. *)
let transcript_provenance_readable existing =
  scan_transcript_rows ~first_line:1 existing
  |> Result.map (fun (_ : scanned_rows) -> ())
;;

let find_indexed_provenance index ~provenance =
  let* () = validate_delivery_slot_owner provenance in
  let* quarantine = quarantine_of index provenance.Keeper_chat_delivery_identity.delivery_key in
  match quarantine with
  | Some detail ->
    Error
      (Printf.sprintf
         "Keeper chat delivery key has quarantined invalid provenance: %s"
         detail)
  | None ->
    let execution_identity_available =
      match provenance.Keeper_chat_delivery_identity.transcript_slot with
      | Keeper_chat_delivery_identity.Tool_call { execution_id; ordinal } ->
        let* execution = index.executions.find execution_id in
        (match execution with
         | None -> Ok ()
         | Some (Unique_execution owner)
           when execution_owner_matches owner
                  ~delivery_key:provenance.delivery_key
                  ~ordinal ->
           Ok ()
         | Some (Unique_execution _) ->
           Error
             "canonical Keeper execution_id belongs to a different delivery or tool ordinal"
         | Some Reused_execution ->
           Error
             "canonical Keeper execution_id is reused by multiple deliveries or tool ordinals")
      | Keeper_chat_delivery_identity.Accepted_user
      | Keeper_chat_delivery_identity.Tool_delivery _
      | Keeper_chat_delivery_identity.Terminal_result
      | Keeper_chat_delivery_identity.Settled_failure
      | Keeper_chat_delivery_identity.Approval_request
      | Keeper_chat_delivery_identity.Approval_resolution
      | Keeper_chat_delivery_identity.Approval_replay
      | Keeper_chat_delivery_identity.Approval_replay_correction
      | Keeper_chat_delivery_identity.Approval_continuation
      | Keeper_chat_delivery_identity.Autonomous_input_binding _ -> Ok ()
    in
    let* () = execution_identity_available in
    let ordinal =
      match provenance.Keeper_chat_delivery_identity.transcript_slot with
      | Keeper_chat_delivery_identity.Tool_call { ordinal; _ }
      | Keeper_chat_delivery_identity.Tool_delivery { ordinal } -> Some ordinal
      | Keeper_chat_delivery_identity.Accepted_user
      | Keeper_chat_delivery_identity.Terminal_result
      | Keeper_chat_delivery_identity.Settled_failure
      | Keeper_chat_delivery_identity.Approval_request
      | Keeper_chat_delivery_identity.Approval_resolution
      | Keeper_chat_delivery_identity.Approval_replay
      | Keeper_chat_delivery_identity.Approval_replay_correction
      | Keeper_chat_delivery_identity.Approval_continuation
      | Keeper_chat_delivery_identity.Autonomous_input_binding _ -> None
    in
    let* tool_ordinal =
      match ordinal with
      | None -> Ok None
      | Some ordinal -> index.tool_ordinals.find (provenance.delivery_key, ordinal)
    in
    (match tool_ordinal with
     | Some (Unique_tool_ordinal (existing_slot, row_id)) ->
       if
         Keeper_chat_delivery_identity.transcript_slot_equal
           existing_slot
           provenance.transcript_slot
       then Ok (Some row_id)
       else
         Error
           "Keeper chat tool ordinal is occupied by a conflicting execution identity"
     | Some Duplicate_tool_ordinal ->
       Error "duplicate Keeper chat tool ordinal rows"
     | None ->
       let* valid = index.valid.find provenance in
       (match valid with
        | None -> Ok None
        | Some (Unique_provenance row) -> Ok (Some row.row_id)
        | Some Duplicate_provenance ->
          Error "duplicate Keeper chat delivery provenance rows"))
;;

let find_indexed_settled_failure index ~delivery_key =
  match find_indexed_provenance index
          ~provenance:{ Keeper_chat_delivery_identity.delivery_key; transcript_slot = Settled_failure }
  with
  | (Error _ | Ok (Some _)) as existing -> existing
  | Ok None ->
    (* The exact lookup checked the delivery's quarantine before this search.
       A terminal failure and its settlement describe the same failed request. *)
    let terminal =
      { Keeper_chat_delivery_identity.delivery_key; transcript_slot = Terminal_result }
    in
    let* valid = index.valid.find terminal in
    (match valid with
     | Some (Unique_provenance { row_id; role }) ->
       Ok (if Role.equal role Role.Request_failure then Some row_id else None)
     | None -> Ok None
     | Some Duplicate_provenance -> Error "duplicate Keeper chat delivery provenance rows")
;;

let has_indexed_execution index execution_id =
  Result.map Option.is_some (index.executions.find execution_id)
;;

let has_indexed_execution_elsewhere index ~delivery_key execution_id =
  let open Result.Syntax in
  let+ row = index.executions.find execution_id in
  match row with
  | None -> false
  | Some (Unique_execution owner) ->
    not (Keeper_chat_delivery_identity.delivery_key_equal owner.delivery_key delivery_key)
  | Some Reused_execution -> true
;;

let free_tool_ordinals index ~delivery_key calls =
  let rec number ordinal = function
    | [] -> Ok []
    | call :: rest as calls ->
      let* taken = index.tool_ordinals.find (delivery_key, ordinal) in
      (match taken with
       | Some (Unique_tool_ordinal _ | Duplicate_tool_ordinal) -> number (ordinal + 1) calls
       | None ->
         let+ rest = number (ordinal + 1) rest in
         (call, ordinal) :: rest)
  in
  number 0 calls
;;

let find_indexed_user_row index ~row_id =
  let* user_row = index.user_rows.find row_id in
  match user_row with
  | None -> Ok None
  | Some (Indexed_user_row ({ delivery = Accepted_for delivery_key; _ } as row)) ->
    let* quarantine = quarantine_of index delivery_key in
    (match quarantine with
     | Some detail ->
       Error
         (Printf.sprintf "the delivery of user row %s has quarantined provenance: %s" row_id
            detail)
     | None -> Ok (Some row))
  | Some (Indexed_user_row ({ delivery = No_accepted_delivery; _ } as row)) -> Ok (Some row)
  | Some (Poisoned_user_row detail) ->
    Error (Printf.sprintf "user row %s poisons its delivery key: %s" row_id detail)
  | Some Duplicate_user_row -> Error (Printf.sprintf "two user rows carry the row id %s" row_id)
;;
