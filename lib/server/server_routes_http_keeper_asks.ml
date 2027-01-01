open Server_auth

module Http = Http_server_eio

(* POST /api/v1/keepers/ask-answer

   The operator answers a Keeper's question from whichever surface they happen
   to be at. Two surfaces can submit for the same ask at once. Answers for one
   Keeper are recorded inside that Keeper's queue owner lock
   ([Keeper_ask_answer_wake.answer]), so the second submission reads the first
   answer and gets it back as a conflict, not a bare rejection: the surface
   showing it has to be able to say what was chosen. *)
let ask_answer_failure_status = function
  | Keeper_ask_store.Ask_not_found _ -> `Not_found
  | Keeper_ask_store.Already_answered _ | Keeper_ask_store.Already_withdrawn _ -> `Conflict
  | Keeper_ask_store.Rejected _ -> `Bad_request
  | Keeper_ask_store.Admission_failed Permission_denied -> `Forbidden
  | Keeper_ask_store.Admission_failed Source_changed -> `Conflict
  | Keeper_ask_store.Admission_failed Cannot_verify -> `Service_unavailable
  | Keeper_ask_store.Store_failed _ | Keeper_ask_store.Admission_failed (Queue_unavailable _)
  | Keeper_ask_store.Answer_recorded_unconfirmed _ -> `Internal_server_error

let question_ids answers =
  `List (List.map (fun (answer : Keeper_ask.answer) -> `String answer.question_id) answers)

let ask_already_answered_response ~ask_id ~answers ~answered_at =
  (`Conflict,
   `Assoc
     [ "error", `String "ask already answered"
     ; "state", `String "answered"
     ; "ask_id", `String ask_id
     ; "recorded", `Bool true
     ; "answered_at", `Float answered_at
     ; "answered_question_ids", question_ids answers ])

let ask_answer_not_recorded_json ~ask_id detail =
  `Assoc [ "error", `String detail
         ; "ask_id", `String ask_id
         ; "recorded", `Bool false ]

let ask_answer_failure_json ~ask_id failure =
  let detail = Keeper_ask_store.answer_failure_to_string failure in
  match failure with
  | Keeper_ask_store.Already_answered { answers; answered_at; _ } ->
      snd (ask_already_answered_response ~ask_id ~answers ~answered_at)
  | Keeper_ask_store.Answer_recorded_unconfirmed _ ->
      `Assoc [ "error", `String (detail ^ "; reload the question to see what was recorded")
             ; "state", `String "recording_unconfirmed"
             ; "ask_id", `String ask_id
             ; "recorded", `Bool true ]
  | Keeper_ask_store.Already_withdrawn { withdrawn_at; _ } ->
      `Assoc [ "error", `String detail
             ; "state", `String "withdrawn"
             ; "ask_id", `String ask_id
             ; "recorded", `Bool false
             ; "withdrawn_at", `Float withdrawn_at ]
  | Keeper_ask_store.Admission_failed _ ->
      ask_answer_not_recorded_json ~ask_id detail
  | Keeper_ask_store.Ask_not_found _
  | Keeper_ask_store.Rejected _
  | Keeper_ask_store.Store_failed _ ->
      `Assoc [ ("error", `String detail) ]

let ask_answer_refusal_response ~ask_id = function
  | Keeper_ask_answer_wake.Answer_refused failure ->
      ask_answer_failure_status failure, ask_answer_failure_json ~ask_id failure
  | Keeper_ask_answer_wake.Keeper_intake_held operation_id ->
      (`Service_unavailable,
       `Assoc
         [ "error", `String ("the Keeper is shutting down; the answer was not recorded: "
                             ^ Keeper_registry_event_queue.shutdown_reserved_detail operation_id)
         ; "state", `String "keeper_shutting_down"
         ; "ask_id", `String ask_id
         ; "recorded", `Bool false ])
  | Keeper_ask_answer_wake.Keeper_queue_unavailable detail ->
      (`Internal_server_error,
       ask_answer_not_recorded_json ~ask_id
         ("the Keeper's queue is unavailable; the answer was not recorded: " ^ detail))

(* The answer and the Keeper's pointer to it are committed together, so a
   recorded answer always has its pointer in the Keeper's queue. The pointer
   carries the ask_id only; the answer stays in [Keeper_ask_store] and the
   turn reads it there, with the continuation the Keeper recorded when it
   asked. *)
let ask_answer_response ~keeper_name ~ask_id ~actor ~workspace ~answers ~open_remaining =
  let fields =
    [ "recorded", `Bool true
    ; "keeper", `String keeper_name
    ; "ask_id", `String ask_id
    ; "actor", `String actor
    ; "answer_count", `Int (List.length answers)
    ; "answered_question_ids", question_ids answers
    ; "open_remaining", (match open_remaining with Some count -> `Int count | None -> `Null) ]
  in
  let fields = match workspace with
    | Some value -> ("workspace", value) :: fields
    | None -> fields in
  `OK, `Assoc fields

let handle_keeper_ask_answer ~actor state request reqd =
  Http.Request.read_body_async reqd (fun body_str ->
      let config = Mcp_server.workspace_config state in
      let base_path = config.base_path in
      let parsed =
        Result.bind (Server_json_object_body.workspace_fields ~config body_str) (fun (fields, workspace) ->
              let string_field name =
                match List.assoc_opt name fields with
                | Some (`String value) when String.trim value <> "" -> Ok (String.trim value)
                | Some _ | None -> Error (Printf.sprintf "%s (string) is required" name)
              in
              let open Result.Syntax in
              let* keeper_name = string_field "name" in
              let* ask_id = string_field "ask_id" in
              let* submissions =
                match List.assoc_opt "answers" fields with
                | Some answers -> Keeper_ask.submissions_of_json answers
                | None -> Error "answers (array) is required"
              in
              let session_id =
                match List.assoc_opt "session_id" fields with
                | Some (`String value) -> Some (String.trim value)
                | Some _ | None -> None
              in
              Ok (keeper_name, ask_id, submissions, session_id, workspace))
      in
      match parsed with
      | Error message ->
          respond_json_value_with_cors ~status:`Bad_request request reqd
            (Server_keeper_chat_request.keeper_chat_stream_error_json message)
      | Ok (keeper_name, ask_id, submissions, session_id, workspace) ->
            Server_auth_gate_wrappers.with_keeper_access
              reqd
              ~scope:Server_auth_context.Private_mutate
              ~keeper:keeper_name
              (fun () ->
            let responder =
              {
                Keeper_ask.surface = Surface_ref.Dashboard { session_id };
                actor_id = Some actor;
                display_name = None;
              }
            in
            let now = Time_compat.now () in
            match
              Keeper_ask_answer_wake.answer ~base_path ~keeper_name ~ask_id ~submissions
                ~responder ~now
            with
            | Error failure ->
                let status, body = ask_answer_refusal_response ~ask_id failure in
                Log.Keeper.info "keeper_ask_answer: keeper=%s ask_id=%s actor=%s refused=%s"
                  keeper_name ask_id actor (Yojson.Safe.to_string body);
                respond_json_value_with_cors ~status request reqd body
            | Ok answers ->
                Log.Keeper.info "keeper_ask_answer: keeper=%s ask_id=%s actor=%s answers=%d"
                  keeper_name ask_id actor (List.length answers);
                let status, body =
                  ask_answer_response ~keeper_name ~ask_id ~actor ~workspace ~answers
                    ~open_remaining:
                      (Keeper_ask_store.observed_open_count ~base_path ~keeper_name ~ask_id ~after:`Answered)
                in
                respond_json_value_with_cors ~status request reqd body))
