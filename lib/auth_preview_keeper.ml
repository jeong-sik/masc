(* See the interface. *)

module R = Login_routes
module Ks = Authz_keeper_state
module Instructions = Shared_types.Personal_keeper_instructions

let keepers_path = "/api/v1/auth/keepers"
let assign_path = keepers_path ^ "/assign"
let readers_path = keepers_path ^ "/readers"
let turn_path = keepers_path ^ "/turn"
let conversation_path = keepers_path ^ "/conversation"
let conversation_entry_prefix = conversation_path ^ "/"
let error status text = R.json status [ "error", `String text ]
let make_shape =
  {|The body is {"keeper_id": "<name>"}, with "instructions": "<text>" and "activation_mode": "on_demand" or "autonomous" when you choose them.|}
;;

let assign_shape =
  {|The body is {"keeper_id": "<name>", "runtime_id": "<id>"}. To connect a first model only, add "if_unassigned": true last.|}
;;
let readers_shape = {|The body is {"keeper_id": "<name>", "readers": "owner_only" or "shared_pool"}.|}
let unknown_keeper = "No Keeper of yours has this name."
let unknown_runtime = "No model of yours has this id."
let not_recorded = "The Keeper could not be recorded."
let blank_instructions = "The instructions are blank. Leave them out for the default ones."

(* JSON writes one byte of text as six at most ([\u0001]), and the other fields
   and the braces are short. *)
let max_make_body_bytes = (6 * Instructions.max_bytes) + 4096

let long_instructions =
  Printf.sprintf "The instructions are longer than %d bytes." Instructions.max_bytes
;;

let defined_before =
  "You made this Keeper before, and its instructions or its activation mode differ. Nothing was changed. Use another name for a Keeper with these."
;;

let defined_meanwhile =
  "The Keeper was made, and another request of yours gave it other instructions or another activation mode at the same time. It has those. Use another name for a Keeper with these."
;;

let not_defined =
  "The Keeper is recorded, but the server could not confirm the definition it starts the Keeper from. Make it again with the same name. If that fails too, ask the operator of this server."
;;

open Result.Syntax

let json_of body =
  match Yojson.Safe.from_string body with
  | exception Yojson.Json_error (_ : string) -> None
  | json -> Some json
;;

(* The name a person chose is an id of the log and names no folder: the engine
   name the server draws does. So a Keeper is found by the id alone, and one
   made before a rule of Keeper names stays its owner's to run and to read. *)
let keeper_id_of name =
  Authz_types.Keeper_id.of_string name
  |> Result.map_error (fun id_error ->
    "The Keeper name is not an id: " ^ Authz_id.error_to_string id_error)
;;

let keeper_id_answer name = keeper_id_of name |> Result.map_error (error R.Bad_request_400)

let runtime_id_of id =
  Authz_types.Runtime_id.of_string id
  |> Result.map_error (fun (_ : Authz_id.error) -> error R.Bad_request_400 unknown_runtime)
;;

(* The policy the turns of a Keeper made here run under: the owner runs it,
   alone or on their own request, on any Runtime of theirs it is given, with
   what that Runtime's Self grant allows (user decision 2026-11-09). The
   Runtime and the effects are limited by the assignment and the Self grant,
   so this policy limits only the channels. *)
let own_keeper_turn_scope =
  { Authz_types.Authorization_scope.runtimes = Authz_types.Runtime_scope.all
  ; channels =
      Authz_types.Channel_scope.only
        (Authz_types.Channel.Set.of_list Authz_types.Channel.[ Autonomous; Direct ])
  ; allowed_effects = Authz_types.Effect_scope.all
  }
;;

let refusal_answer (refusal : Ks.refusal) =
  match refusal with
  | Ks.Not_made (_ : Authz_types.Keeper_id.t) -> error R.Not_found_404 unknown_keeper
  | Ks.Runtime_not_made (_ : Authz_types.Runtime_id.t) | Ks.Not_the_owners_runtime _ ->
    error R.Not_found_404 unknown_runtime
  | Ks.User_not_active (_ : Authz_types.User_id.t) ->
    (* An Admin disabled the person after the gate read the log. *)
    error R.Forbidden_403 "The principal is not active."
  | Ks.Already_made (_ : Authz_types.Keeper_id.t)
  | Ks.Engine_name_already_used (_ : Authz_types.Engine_name.t)
  | Ks.Made_for_another _
  | Ks.Not_a_human _
  | Ks.Not_a_keeper_author _
  | Ks.Policy_named_before (_ : Authz_types.Policy_id.t) ->
    (* The gate let a human through, who writes in their own name, the
       policy id is drawn fresh, and [make] answers a Keeper the person made
       before from the log without writing. *)
    Log.Server.warn "A Keeper record was refused: %s" (Ks.refusal_to_string refusal);
    error R.Internal_error_500 not_recorded
;;

let failed (error_ : Authz_keeper.error) =
  match error_ with
  | Authz_keeper.Refused refusal -> refusal_answer refusal
  | Authz_keeper.Id_not_drawn _
  | Authz_keeper.Engine_name_not_drawn _
  | Authz_keeper.Body_not_built _
  | Authz_keeper.Commit_failed _ ->
    Log.Server.warn "A Keeper record was not written: %s" (Authz_keeper.error_detail error_);
    error R.Service_unavailable_503 not_recorded
;;

let keeper_json keeper_id members =
  R.json R.Ok_200 (("keeper_id", `String (Authz_types.Keeper_id.to_string keeper_id)) :: members)
;;

(* The Keepers of the state the zone can be trusted for. An answer that says
   a Keeper is there is read from it, and a zone that cannot be trusted
   answers no such thing. *)
let keepers_of zone =
  Result.map
    (fun (trusted : Authz_zone.trusted) ->
      (trusted :> Authz_zone.snapshot).Authz_zone.state.Authz_state.keepers)
    (Authz_zone.read zone)
;;

let list state user_id =
  R.json
    R.Ok_200
    [ ( "keepers"
      , `List
          (List.map
             (fun (keeper_id, (keeper : Ks.keeper)) ->
               `Assoc
                 [ "keeper_id", `String (Authz_types.Keeper_id.to_string keeper_id)
                 ; "engine_name", `String (Authz_types.Engine_name.to_string keeper.Ks.engine_name)
                 ; ( "runtime_id"
                   , match keeper.Ks.runtime with
                     | None -> `Null
                     | Some runtime_id -> `String (Authz_types.Runtime_id.to_string runtime_id) )
                 ; "readers", `String (Authz_keeper_event.readers_to_string keeper.Ks.readers)
                 ])
             (Authz_keeper.owned state user_id)) )
    ]
;;

(* The server draws a Keeper's engine name; no person chooses it (RFC
   a-persons-keeper-runs-on-the-engine 3.2). The name is not a secret: the
   operator reads it on disk and in logs, and the Board shows it as an author
   and as the [@name] of a Direct post. Who may read or run the Keeper is read
   from its owner in the log, not from knowing the name. Sixteen random bytes
   keep two draws apart. [kp-] and 32 hex characters make 35 bytes, inside the
   64 of a Board id ([Validation.Id_shape]), so a post can name the Keeper
   (issue #55858). *)
let engine_name_prefix = "kp-"
let engine_name_random_bytes = 16

let draw_engine_name () =
  Random_id.prefixed ~prefix:engine_name_prefix ~bytes:engine_name_random_bytes
;;

let make_request_of body =
  let bad_shape = Error (error R.Bad_request_400 make_shape) in
  let request ?instructions ?activation_mode name =
    let* instructions =
      match instructions with
      | None -> Ok None
      | Some text ->
        (match Instructions.of_string text with
         | Ok value -> Ok (Some (Instructions.to_string value))
         | Error Instructions.Blank -> Error (error R.Bad_request_400 blank_instructions)
         | Error (Instructions.Too_long _) -> Error (error R.Bad_request_400 long_instructions))
    in
    let choice activation_mode =
      Ok (name, { Person_keeper_declaration.activation_mode; instructions })
    in
    match activation_mode with
    | None -> choice None
    | Some text ->
      (match Person_keeper_declaration.activation_mode_of_string text with
       | Some mode -> choice (Some mode)
       | None -> bad_shape)
  in
  match json_of body with
  | Some (`Assoc fields) ->
    (match List.sort (fun (a, _) (b, _) -> String.compare a b) fields with
     | [ "keeper_id", `String name ] -> request name
     | [ "instructions", `String instructions; "keeper_id", `String name ] ->
       request name ~instructions
     | [ "activation_mode", `String activation_mode; "keeper_id", `String name ] ->
       request name ~activation_mode
     | [ "activation_mode", `String activation_mode
       ; "instructions", `String instructions
       ; "keeper_id", `String name
       ] -> request name ~instructions ~activation_mode
     | _ -> bad_shape)
  | Some _ | None -> bad_shape
;;

(* The definition the engine starts the Keeper from. The log is written first
   because its record draws the engine name the file is named by, so a request
   that stopped between the two is finished by making the Keeper again. *)
let define ~base_path ~engine_name ~conflict declaration =
  let written =
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      Person_keeper_declaration.commit
        ~base_path
        ~engine_name:(Authz_types.Engine_name.to_string engine_name)
        declaration)
  in
  match written with
  | Ok Person_keeper_declaration.Created -> Ok "written"
  | Ok Person_keeper_declaration.Already_present -> Ok "existing"
  | Error (Person_keeper_declaration.Other_values_present _) ->
    Error (error R.Conflict_409 conflict)
  | Error
      (( Person_keeper_declaration.Name_not_a_file_component _
       | Person_keeper_declaration.Path_unreadable _
       | Person_keeper_declaration.Path_escapes_base_path _
       | Person_keeper_declaration.Read_failed _
       | Person_keeper_declaration.Write_failed _ ) as failure) ->
    Log.Server.warn
      "A person's Keeper has no definition the server can confirm: %s"
      (Person_keeper_declaration.error_message failure);
    Error (error R.Service_unavailable_503 not_defined)
;;

let make zone user_id ~base_path ~body =
  let answer =
    let* name, choice = make_request_of body in
    (* Asked of a new Keeper only: one the person made before is found by the
       id it has. *)
    let new_name = Keeper_id.Keeper_name.of_string name in
    let* keeper_id =
      match keeper_id_of name, new_name with
      | Ok keeper_id, (Ok (_ : Keeper_id.Keeper_name.t) | Error (_ : string)) -> Ok keeper_id
      | Error (_ : string), Error reason | Error reason, Ok (_ : Keeper_id.Keeper_name.t) ->
        Error (error R.Bad_request_400 reason)
    in
    (* Before the log record, so that text the engine would refuse records no
       Keeper. *)
    let* declaration =
      Person_keeper_declaration.make ~keeper_id choice
      |> Result.map_error (fun reason ->
        error R.Bad_request_400 (Printf.sprintf "The instructions are refused: %s." reason))
    in
    let recorded () =
      match keepers_of zone with
      | Error uncertain -> Error (R.zone_uncertain uncertain)
      | Ok keepers ->
        (* A Keeper of this name that another person made is another
           Keeper: it is not read here, and it does not take the name. *)
        Ok (Ks.find keepers ~owner:user_id keeper_id)
    in
    let answered ?(conflict = defined_before) record (keeper : Ks.keeper) =
      let* definition =
        define ~base_path ~engine_name:keeper.Ks.engine_name ~conflict declaration
      in
      Ok (keeper_json keeper_id [ "record", `String record; "definition", `String definition ])
    in
    let* before = recorded () in
    match before with
    | Some keeper -> answered "existing" keeper
    | None ->
      let* (_ : Keeper_id.Keeper_name.t) =
        Result.map_error (error R.Bad_request_400) new_name
      in
      let made =
        Authz_keeper.make
          zone
          ~user_id
          ~keeper_id
          ~turn_scope:own_keeper_turn_scope
          ~draw:Auth.generate_token
          ~draw_engine_name
      in
      let* after = recorded () in
      (match made, after with
       | Ok (), Some keeper -> answered ~conflict:defined_meanwhile "made" keeper
       (* Another request of the person can make the Keeper between the read
          above and this write. The log then has it. *)
       | Error (_ : Authz_keeper.error), Some keeper -> answered "existing" keeper
       | Error error_, None -> Error (failed error_)
       | Ok (), None ->
         Log.Server.warn "A Keeper record was written and is not in the log";
         Error (error R.Internal_error_500 not_recorded))
  in
  Result.fold ~ok:Fun.id ~error:Fun.id answer
;;

type assignment_request = Set_model | First_model

let assign zone user_id ~body =
  let answer =
    let* name, runtime, request =
      match json_of body with
      | Some (`Assoc [ ("keeper_id", `String name); ("runtime_id", `String runtime) ]) ->
        Ok (name, runtime, Set_model)
      | Some
          (`Assoc
             [ ("keeper_id", `String name)
             ; ("runtime_id", `String runtime)
             ; ("if_unassigned", `Bool true)
             ]) -> Ok (name, runtime, First_model)
      | Some _ | None -> Error (error R.Bad_request_400 assign_shape)
    in
    let* keeper_id = keeper_id_answer name in
    let* runtime_id = runtime_id_of runtime in
    let assigned record =
      keeper_json
        keeper_id
        [ "runtime_id", `String (Authz_types.Runtime_id.to_string runtime_id)
        ; "record", `String record
        ]
    in
    let* keepers = Result.map_error R.zone_uncertain (keepers_of zone) in
    match request with
    | First_model ->
      let* first =
        Authz_keeper.assign_first zone ~user_id ~keeper_id ~runtime_id
        |> Result.map_error failed
      in
      (match first with
       | Authz_keeper.Assigned_first -> Ok (assigned "assigned")
       | Authz_keeper.Already_connected current ->
         if Authz_types.Runtime_id.equal current runtime_id
         then Ok (assigned "existing")
         else
           Error
             (R.json R.Conflict_409
                [ "error", `String "Another model is already connected. Nothing was changed."
                ; "code", `String "runtime_already_assigned"
                ]))
    | Set_model ->
      (match Ks.find keepers ~owner:user_id keeper_id with
       | Some
           { Ks.runtime = Some current
           ; owner = _
           ; engine_name = _
           ; policy_id = _
           ; turn_scope = _
           ; readers = _
           }
         when Authz_types.Runtime_id.equal current runtime_id -> Ok (assigned "existing")
       | Some (_ : Ks.keeper) | None ->
         (match Authz_keeper.assign zone ~user_id ~keeper_id ~runtime_id with
          | Ok () -> Ok (assigned "assigned")
          | Error error_ -> Error (failed error_)))
  in
  Result.fold ~ok:Fun.id ~error:Fun.id answer
;;

(* The owner puts their Keeper in the shared pool or takes it out (RFC
   keeper-events-reach-their-readers D6). The pool reads its private records
   in full, tool results included. *)
let set_readers zone user_id ~body =
  let answer =
    let* name, readers =
      match json_of body with
      | Some (`Assoc [ ("keeper_id", `String name); ("readers", `String label) ]) ->
        (match Authz_keeper_event.readers_of_string label with
         | Some readers -> Ok (name, readers)
         | None -> Error (error R.Bad_request_400 readers_shape))
      | Some _ | None -> Error (error R.Bad_request_400 readers_shape)
    in
    let* keeper_id = keeper_id_answer name in
    let answered record =
      keeper_json
        keeper_id
        [ "readers", `String (Authz_keeper_event.readers_to_string readers)
        ; "record", `String record
        ]
    in
    match keepers_of zone with
    | Error uncertain -> Error (R.zone_uncertain uncertain)
    | Ok keepers ->
      (match Ks.find keepers ~owner:user_id keeper_id with
       | Some
           { Ks.readers = current
           ; owner = _
           ; engine_name = _
           ; policy_id = _
           ; turn_scope = _
           ; runtime = _
           }
         when Authz_keeper_event.equal_readers current readers -> Ok (answered "existing")
       | Some (_ : Ks.keeper) | None ->
         (match Authz_keeper.set_readers zone ~user_id ~keeper_id readers with
          | Ok () -> Ok (answered "set")
          | Error error_ -> Error (failed error_)))
  in
  Result.fold ~ok:Fun.id ~error:Fun.id answer
;;
