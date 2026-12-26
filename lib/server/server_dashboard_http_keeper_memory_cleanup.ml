(** Admin-only exact cleanup boundaries for Keeper-owned derived state. *)

module Context = Keeper_librarian_context
module Unwritable = Keeper_tool_memory_validation

open Result.Syntax
let permission = Masc_domain.CanAdmin
let prefix = Server_dashboard_http_keeper_api_types.keeper_api_prefix

type target =
  | Current_memory of string
  | Memory_correction of string
  | Working_context of string

let route path =
  if not (String.starts_with ~prefix path)
  then None
  else
    match
      String.sub path (String.length prefix) (String.length path - String.length prefix)
      |> String.split_on_char '/'
    with
    | [ keeper_name; "memory"; "retractions" ] when keeper_name <> "" ->
      Some (Current_memory keeper_name)
    | [ keeper_name; "memory"; "corrections" ] when keeper_name <> "" ->
      Some (Memory_correction keeper_name)
    | [ keeper_name; "working-context"; "source-retractions" ]
      when keeper_name <> "" ->
      Some (Working_context keeper_name)
    | _ -> None
;;

type retraction =
  { memory_id : string
  ; reason : string
  }

type current_memory_request =
  { plan_id : string
  ; retractions : retraction list
  }

type correction_request =
  { plan_id : string
  ; memory_id : string
  ; claim : string
  }

type working_context_request =
  { plan_id : string
  ; expected_version : Context.version
  ; expected_snapshot_sha256 : string
  ; source_references : string list
  }

let nonempty_trimmed_string name fields =
  let* value = Server_request_fields.member name fields in
  match value with
  | `String value
    when value <> "" && String.equal value (String.trim value) ->
    Ok value
  | _ -> Error (name ^ " must be a non-empty trimmed string")
;;

let positive_int name fields =
  let* value = Server_request_fields.member name fields in
  match value with
  | `Int value when value > 0 -> Ok value
  | _ -> Error (name ^ " must be a positive integer")
;;

let snapshot_sha256 fields =
  let* value = nonempty_trimmed_string "expected_snapshot_sha256" fields in
  if String_util.is_lowercase_sha256_hex value
  then Ok value
  else
    Error
      "expected_snapshot_sha256 must be exactly 64 lowercase hexadecimal characters"
;;

let list_field name fields =
  let* value = Server_request_fields.member name fields in
  match value with
  | `List values -> Ok values
  | _ -> Error (name ^ " must be an array")
;;

let parse_current_memory_request body =
  let* json = Json_util.parse body in
  let* fields =
    Json_decode_fields.object_fields
      ~context:"request"
      ~required:[ "plan_id"; "retractions" ]
      json
  in
  let* plan_id = nonempty_trimmed_string "plan_id" fields in
  let* rows = list_field "retractions" fields in
  if rows = []
  then Error "retractions must be a non-empty array"
  else
    let rec decode index seen = function
      | [] -> Ok []
      | json :: rest ->
        let* row =
          Json_decode_fields.object_fields
            ~context:(Printf.sprintf "retractions[%d]" index)
            ~required:[ "memory_id"; "reason" ]
            json
        in
        let* memory_id = nonempty_trimmed_string "memory_id" row in
        let* reason = nonempty_trimmed_string "reason" row in
        if not (Keeper_memory_os_types.is_memory_id memory_id)
        then Error (Printf.sprintf "retractions[%d].memory_id is invalid" index)
        else if Set_util.StringSet.mem memory_id seen
        then Error ("retractions repeats memory_id: " ^ memory_id)
        else
          let* tail =
            decode
              (index + 1)
              (Set_util.StringSet.add memory_id seen)
              rest
          in
          Ok ({ memory_id; reason } :: tail)
    in
    let* retractions = decode 0 Set_util.StringSet.empty rows in
    Ok { plan_id; retractions }
;;

(* A correction reads the ordinary projection, which holds no personal fact.
   A personal id is refused here, before it can answer "not current". *)
let parse_correction_request body =
  let* json = Json_util.parse body in
  let* fields =
    Json_decode_fields.object_fields
      ~context:"request"
      ~required:[ "plan_id"; "memory_id"; "claim" ]
      json
  in
  let* plan_id = nonempty_trimmed_string "plan_id" fields in
  let* memory_id = nonempty_trimmed_string "memory_id" fields in
  let* claim = nonempty_trimmed_string "claim" fields in
  if Keeper_memory_os_types.is_ordinary_memory_id memory_id
  then Ok { plan_id; memory_id; claim }
  else Error "memory_id must name an ordinary memory"
;;

let parse_working_context_request body =
  let* json = Json_util.parse body in
  let* fields =
    Json_decode_fields.object_fields
      ~context:"request"
      ~required:
        [ "expected_generation"
        ; "expected_revision"
        ; "expected_snapshot_sha256"
        ; "plan_id"
        ; "source_references"
        ]
      json
  in
  let* plan_id = nonempty_trimmed_string "plan_id" fields in
  let* expected_generation = nonempty_trimmed_string "expected_generation" fields in
  let* expected_revision = positive_int "expected_revision" fields in
  let* expected_snapshot_sha256 = snapshot_sha256 fields in
  let* values = list_field "source_references" fields in
  if values = []
  then Error "source_references must be a non-empty array"
  else
    let rec decode index seen = function
      | [] -> Ok []
      | `String reference :: rest
        when reference <> "" && String.equal reference (String.trim reference) ->
        if Set_util.StringSet.mem reference seen
        then Error ("source_references repeats reference: " ^ reference)
        else
          let* tail =
            decode
              (index + 1)
              (Set_util.StringSet.add reference seen)
              rest
          in
          Ok (reference :: tail)
      | _ :: _ ->
        Error
          (Printf.sprintf
             "source_references[%d] must be a non-empty trimmed string"
             index)
    in
    let* source_references = decode 0 Set_util.StringSet.empty values in
    Ok
      { plan_id
      ; expected_version = expected_generation, expected_revision
      ; expected_snapshot_sha256
      ; source_references
      }
;;

let respond_error request reqd ~status ~(code : Server_refusal.Code.t) detail =
  Server_no_store.json
    request
    reqd
    ~status
    (`Assoc
       [ "ok", `Bool false
       ; Server_refusal.code_field code
       ; "error", `String detail
       ])
;;

type retraction_result =
  | Retraction_committed of Librarian_log.commit
  | Retraction_not_current

type retractions_outcome =
  { answered : (retraction * retraction_result) list
  ; stopped : (retraction * Unwritable.memory_unwritable) option
  }

(* Each retraction is one direct write to the Keeper's Memory writer, in the
   order of the request, on the trace [plan_id]. A failure stops the
   batch. Preserve evidence about the last attempted retraction. *)
let retract_through_writer ~base_path ~keeper ~actor (parsed : current_memory_request) =
  let stopped_at retraction why answered =
    { answered = List.rev answered; stopped = Some (retraction, why) }
  in
  match Keeper_memory_writers.find ~base_path with
  | None ->
    (match parsed.retractions with
     | [] -> { answered = []; stopped = None }
     | first :: _ -> stopped_at first Unwritable.No_writer_in_process [])
  | Some writers ->
    let rec next answered = function
      | [] -> { answered = List.rev answered; stopped = None }
      | ({ memory_id; reason } as retraction) :: rest ->
        (match
           Librarian_writers.write
             writers
             keeper
             ~by:(Librarian_effects.Operator actor)
             ~trace:parsed.plan_id
             (Retract { id = memory_id; reason })
         with
         | Written commit -> next ((retraction, Retraction_committed commit) :: answered) rest
         | Already_absent -> next ((retraction, Retraction_not_current) :: answered) rest
         | Already_held | Already_done ->
           stopped_at retraction Unwritable.Answer_of_another_write answered
         | Refused refusal ->
           stopped_at retraction (Unwritable.Refused_past_validation refusal) answered
         | Not_a_snapshot refusal ->
           stopped_at retraction (Unwritable.Not_a_snapshot refusal) answered
         | Recovery_required evidence ->
           stopped_at retraction (Unwritable.Recovery_required evidence) answered
         | Unavailable (Store_stopped stop) ->
           stopped_at retraction (Unwritable.Store_stopped stop) answered
         | Unavailable Writers_closed ->
           stopped_at retraction Unwritable.No_writer_in_process answered
         | Unavailable Keeper_retired ->
           stopped_at retraction Unwritable.Keeper_not_registered answered)
    in
    next [] parsed.retractions
;;

(* A committed retraction says what left Memory in the two fields the
   Keeper's retraction receipt uses. *)
let retraction_json (({ memory_id; reason = (_ : string) } : retraction), result) =
  match result with
  | Retraction_not_current ->
    `Assoc [ "memory_id", `String memory_id; "outcome", `String "not_current" ]
  | Retraction_committed commit ->
    `Assoc
      ([ "memory_id", `String memory_id
       ; "outcome", `String "retracted"
       ; "revision", `Int commit.revision
       ]
       @ Keeper_tool_memory_runtime.removal_receipt commit.effects)
;;

type correction_outcome =
  | Corrected of Librarian_log.commit
  | Already_corrected
  | Not_current
  | Same_text
  | Claim_rests_on_fact
  | Not_written of Unwritable.memory_unwritable
  | Unreadable of string

let correction_outcome_token = function
  | Corrected (_ : Librarian_log.commit) -> "corrected"
  | Already_corrected -> "already_corrected"
  | Not_current -> "not_current"
  | Same_text -> "same_text"
  | Claim_rests_on_fact -> "claim_rests_on_fact"
  | Not_written why -> Unwritable.memory_unwritable_to_string why
  | Unreadable (_ : string) -> "snapshot_unreadable"
;;

(* A person states the corrected claim, so it stops resting on the premises a
   derived fact was drawn from. Those also say who may be told the claim, so it
   keeps them while one of them is not public. An observed fact keeps where it
   was read. *)
let corrected_basis ~facts (fact : Keeper_memory_os_types.fact)
  : Keeper_memory_os_types.basis
  =
  match fact.basis with
  | Observed _ as basis -> basis
  | Derived _ as basis ->
    if Librarian_plan.rests_on_private
         ~is_public_board_post:Librarian_machine.is_public_board_post
         ~facts
         fact
    then basis
    else Observed Transcript
;;

(* The snapshot is read for the category and the basis, which the person does
   not state. The writer plans against its own Memory, so a fact that left
   after this read is still refused. *)
let correct_through_writer ~base_path ~keeper ~actor (parsed : correction_request) =
  let binding = Keeper_memory_writers.binding ~base_path in
  match binding.table with
  | None -> Not_written Unwritable.No_writer_in_process
  | Some writers ->
    (match
       Keeper_memory_os_current.read_for_keepers_dir
         ~keepers_dir:binding.keepers_dir
         ~keeper_id:keeper
     with
     | Error detail -> Unreadable detail
     | Ok snapshot ->
       let facts =
         match snapshot with
         | None -> []
         | Some (current : Keeper_memory_os_current.t) -> current.facts
       in
       let held id =
         List.find_opt
           (fun fact -> String.equal (Keeper_memory_os_types.memory_id fact) id)
           facts
       in
       (match held parsed.memory_id with
        | None ->
          (match held (Keeper_memory_os_types.memory_id_of_claim parsed.claim) with
           | Some (_ : Keeper_memory_os_types.fact) -> Already_corrected
           | None -> Not_current)
        | Some fact ->
          (match
             Librarian_writers.write
               writers
               keeper
               ~by:(Librarian_effects.Operator actor)
               ~trace:parsed.plan_id
               (Supersede
                  { old = parsed.memory_id
                  ; claim = parsed.claim
                  ; category = fact.category
                  ; basis = corrected_basis ~facts fact
                  })
           with
           | Written commit -> Corrected commit
           | Already_done -> Already_corrected
           | Refused Unknown_fact -> Not_current
           | Refused Supersedes_itself -> Same_text
           (* A corrected fact that stays derived has the premises the old one
              had, and those held without it. Only a derived fact that already
              says the claim can lack one, and only by resting on the fact this
              write takes out. *)
           | Refused (Premises_missing _) -> Claim_rests_on_fact
           | Refused ((Blank_claim | Blank_trace | Malformed_derivation) as refusal) ->
             Not_written (Unwritable.Refused_past_validation refusal)
           | Already_held | Already_absent -> Not_written Unwritable.Answer_of_another_write
           | Not_a_snapshot refusal -> Not_written (Unwritable.Not_a_snapshot refusal)
           | Recovery_required evidence ->
             Not_written (Unwritable.Recovery_required evidence)
           | Unavailable (Store_stopped stop) -> Not_written (Unwritable.Store_stopped stop)
           | Unavailable Writers_closed -> Not_written Unwritable.No_writer_in_process
           | Unavailable Keeper_retired -> Not_written Unwritable.Keeper_not_registered)))
;;

(* Keep the same failure evidence for the operator and Keeper tools. *)
let recovery_fields : Unwritable.memory_unwritable -> (string * Yojson.Safe.t) list = function
  | Recovery_required evidence as reason ->
    let disposition, message =
      Unwritable.memory_retract_failure_effect (Retract_unwritable reason)
    in
    [ "effect_disposition", `String (Tool_result.failure_effect_disposition_to_string disposition)
    ; "what_committed", `String message
    ] @ Unwritable.recovery_fields evidence
  | Store_stopped _ | Keeper_not_registered | No_writer_in_process
  | Refused_past_validation _ | Not_a_snapshot _ | Answer_of_another_write -> []
;;

let status_of_unwritable : Unwritable.memory_unwritable -> Httpun.Status.t = function
  | Recovery_required _ | Store_stopped _ | Keeper_not_registered | No_writer_in_process ->
    `Service_unavailable
  | Refused_past_validation _ | Not_a_snapshot _ | Answer_of_another_write ->
    `Internal_server_error
;;

let handle_current_memory state ~actor request reqd keeper_name body =
  match parse_current_memory_request body with
  | Error detail ->
    respond_error request reqd ~status:`Bad_request
      ~code:Server_refusal.Code.Invalid_request detail
  | Ok parsed ->
    let config = Mcp_server.workspace_config state in
    let outcome =
      retract_through_writer
        ~base_path:config.Workspace.base_path
        ~keeper:keeper_name
        ~actor
        parsed
    in
    let answered = "retractions", `List (List.map retraction_json outcome.answered) in
    Log.Keeper.info
      "admin current Memory retraction keeper=%s actor=%s plan_id=%s answered=%d of %d"
      keeper_name
      actor
      parsed.plan_id
      (List.length outcome.answered)
      (List.length parsed.retractions);
    (match outcome.stopped with
     | None ->
       Server_no_store.json
         request
         reqd
         (`Assoc
            [ "ok", `Bool true
            ; "keeper", `String keeper_name
            ; "plan_id", `String parsed.plan_id
            ; answered
            ])
     | Some (({ memory_id; reason = (_ : string) } : retraction), why) ->
       Server_no_store.json
         request
         reqd
         ~status:(status_of_unwritable why)
         (`Assoc
            ([ "ok", `Bool false
            ; Server_refusal.code_field Server_refusal.Code.(Memory_cleanup Memory_unwritable)
            ; "unwritable", `String (Unwritable.memory_unwritable_to_string why)
            ; "keeper", `String keeper_name
            ; "plan_id", `String parsed.plan_id
            ; "stopped_at_memory_id", `String memory_id
            ; answered
            ] @ recovery_fields why)))
;;

let handle_memory_correction state ~actor request reqd keeper_name body =
  match parse_correction_request body with
  | Error detail ->
    respond_error request reqd ~status:`Bad_request
      ~code:Server_refusal.Code.Invalid_request detail
  | Ok parsed ->
    let config = Mcp_server.workspace_config state in
    let outcome =
      correct_through_writer
        ~base_path:config.Workspace.base_path
        ~keeper:keeper_name
        ~actor
        parsed
    in
    let token = correction_outcome_token outcome in
    Log.Keeper.info
      "admin current Memory correction keeper=%s actor=%s plan_id=%s memory_id=%s outcome=%s"
      keeper_name
      actor
      parsed.plan_id
      parsed.memory_id
      token;
    let named =
      [ "keeper", `String keeper_name
      ; "plan_id", `String parsed.plan_id
      ; "memory_id", `String parsed.memory_id
      ]
    in
    let corrected commit_fields =
      Server_no_store.json
        request
        reqd
        (`Assoc
           ((("ok", `Bool true) :: named)
            @ [ ( "corrected_memory_id"
                , `String (Keeper_memory_os_types.memory_id_of_claim parsed.claim) )
              ; "outcome", `String token
              ]
            @ commit_fields))
    in
    (match outcome with
     | Corrected commit ->
       corrected
         (("revision", `Int commit.revision)
          :: Keeper_tool_memory_runtime.removal_receipt commit.effects)
     | Already_corrected -> corrected []
     | Not_current ->
       respond_error request reqd ~status:`Conflict
         ~code:Server_refusal.Code.(Memory_cleanup Memory_fact_not_current)
         ("memory is not current: " ^ parsed.memory_id)
     | Same_text ->
       respond_error request reqd ~status:`Bad_request
         ~code:Server_refusal.Code.Invalid_request
         "claim is the text this memory already has"
     | Claim_rests_on_fact ->
       respond_error request reqd ~status:`Conflict
         ~code:Server_refusal.Code.(Memory_cleanup Memory_claim_rests_on_fact)
         "claim is the text of a memory that rests on this one"
     | Unreadable detail ->
       respond_error request reqd ~status:`Service_unavailable
         ~code:Server_refusal.Code.(Memory_act Snapshot_unreadable) detail
     | Not_written why ->
       Server_no_store.json
         request
         reqd
         ~status:(status_of_unwritable why)
         (`Assoc
            ((("ok", `Bool false) :: named)
             @ [ Server_refusal.code_field Server_refusal.Code.(Memory_cleanup Memory_unwritable)
               ; "unwritable", `String token
               ]
             @ recovery_fields why)))
;;

let handle_working_context state ~actor request reqd keeper_name body =
  match parse_working_context_request body with
  | Error detail ->
    respond_error request reqd ~status:`Bad_request
      ~code:Server_refusal.Code.Invalid_request detail
  | Ok parsed ->
    let config = Mcp_server.workspace_config state in
    let keepers_dir =
      Config_dir_resolver.keepers_dir_for_base_path
        ~base_path:config.Workspace.base_path
    in
    (match
       Context.retract_sources
         ~keepers_dir
         ~keeper_id:keeper_name
         ~expected_version:parsed.expected_version
         ~expected_snapshot_sha256:parsed.expected_snapshot_sha256
         ~source_references:parsed.source_references
     with
     | Ok snapshot ->
       Log.Keeper.info
         "admin working context source retraction committed keeper=%s actor=%s plan_id=%s generation=%s revision=%d sources=%d"
         keeper_name
         actor
         parsed.plan_id
         snapshot.generation
         snapshot.revision
         (List.length parsed.source_references);
       let receipt projection_fields =
         `Assoc
           ([ "ok", `Bool true
            ; "keeper", `String keeper_name
            ; "plan_id", `String parsed.plan_id
            ; ( "expected_snapshot_sha256"
              , `String parsed.expected_snapshot_sha256 )
            ; "generation", `String snapshot.generation
            ; "revision", `Int snapshot.revision
            ; "snapshot_sha256", `String (Context.snapshot_sha256 snapshot)
            ; ( "retracted_source_references"
              , `List
                  (List.map
                     (fun reference -> `String reference)
                     parsed.source_references) )
            ; "remaining_source_count", `Int (List.length snapshot.sources)
            ; "remaining_pocket_count", `Int (List.length snapshot.pockets)
            ]
            @ projection_fields)
       in
       (match
          Keeper_librarian_context_recall.publish
            ~base_path:config.Workspace.base_path
            ~keepers_dir
            ~keeper_name
            snapshot
        with
        | Ok () ->
          Server_no_store.json
            request
            reqd
            (receipt [ "recall_projection", `String "published" ])
        | Error publish_error ->
          (* A failed publisher may be older than an index another publisher
             just installed. Never delete that index: [Recall.render] owns the
             fail-closed check against the authoritative snapshot version. *)
          Log.Keeper.warn
            ~keeper_name
            "working context cleanup committed but recall publication failed; read side remains fail-closed plan_id=%s: %s"
            parsed.plan_id
            publish_error;
          Server_no_store.json
            request
            reqd
            (receipt
               [ ( "recall_projection"
                 , `String "unavailable_after_publish_failure" )
               ; "recall_projection_error", `String publish_error
               ]))
     | Error Context.Retract_sources_empty ->
       respond_error request reqd ~status:`Bad_request
         ~code:Server_refusal.Code.(Memory_cleanup Empty_source_references)
         "source_references must be non-empty"
     | Error (Context.Retract_source_reference_empty { index }) ->
       respond_error request reqd ~status:`Bad_request
         ~code:Server_refusal.Code.(Memory_cleanup Invalid_source_reference)
         (Printf.sprintf "source_references[%d] is empty or untrimmed" index)
     | Error (Context.Retract_source_reference_duplicate reference) ->
       respond_error request reqd ~status:`Bad_request
         ~code:Server_refusal.Code.(Memory_cleanup Duplicate_source_reference)
         ("duplicate source reference: " ^ reference)
     | Error Context.Retract_snapshot_not_found ->
       respond_error request reqd ~status:`Not_found
         ~code:Server_refusal.Code.(Memory_cleanup Working_context_not_found)
         "working context snapshot not found"
     | Error Context.Retract_snapshot_sha256_invalid ->
       respond_error request reqd ~status:`Bad_request
         ~code:Server_refusal.Code.(Memory_cleanup Invalid_expected_snapshot_sha256)
         "expected_snapshot_sha256 is invalid"
     | Error
         (Context.Retract_snapshot_conflict
            { expected_version
            ; observed_version
            ; expected_snapshot_sha256
            ; observed_snapshot_sha256
            }) ->
       let expected_generation, expected_revision = expected_version in
       let observed_generation, observed_revision =
         match observed_version with
         | None -> `Null, `Null
         | Some (generation, revision) -> `String generation, `Int revision
       in
       Server_no_store.json
         request
         reqd
         ~status:`Conflict
         (`Assoc
            [ "ok", `Bool false
            ; Server_refusal.code_field Server_refusal.Code.(Memory_cleanup Snapshot_conflict)
            ; "expected_generation", `String expected_generation
            ; "expected_revision", `Int expected_revision
            ; "expected_snapshot_sha256", `String expected_snapshot_sha256
            ; "observed_generation", observed_generation
            ; "observed_revision", observed_revision
            ; ( "observed_snapshot_sha256"
              , match observed_snapshot_sha256 with
                | None -> `Null
                | Some value -> `String value )
            ])
     | Error (Context.Retract_source_not_found reference) ->
       respond_error request reqd ~status:`Conflict
         ~code:Server_refusal.Code.(Memory_cleanup Source_reference_not_current)
         ("source reference is not current: " ^ reference)
     | Error (Context.Retract_sources_persistence_failed detail) ->
       respond_error request reqd ~status:`Service_unavailable
         ~code:Server_refusal.Code.(Memory_cleanup Working_context_store_unavailable) detail)
;;

let handle_post state ~actor request reqd target body =
  let keeper_name =
    match target with
    | Current_memory keeper_name
    | Memory_correction keeper_name
    | Working_context keeper_name -> keeper_name
  in
  if not (Keeper_config.validate_name keeper_name)
  then
    respond_error request reqd ~status:`Bad_request
      ~code:Server_refusal.Code.(Memory_cleanup Invalid_keeper_name) "invalid keeper name"
  else
    match target with
    | Current_memory keeper_name ->
      handle_current_memory state ~actor request reqd keeper_name body
    | Memory_correction keeper_name ->
      handle_memory_correction state ~actor request reqd keeper_name body
    | Working_context keeper_name ->
      handle_working_context state ~actor request reqd keeper_name body
;;
