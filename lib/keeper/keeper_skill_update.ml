(** [keeper_skill_update] — replace the body of an already-published Skill.

    [keeper_skill_publish] creates and refuses an existing package. This tool
    edits one: it names the package and the content revision it read, and the
    server-side editor re-reads the file under its path lock and refuses a
    stale revision before writing a byte. A Keeper that edits what another
    Keeper changed in the meantime is told so instead of overwriting it. *)

module Update = Workspace_skill_update

open Result.Syntax

type request_error =
  | Malformed of string
  | Invalid_reference of string
  | Invalid_evidence of Update.evidence_error
  | Source_not_permitted of string

let request_error_code = function
  | Malformed _ -> "invalid_skill_update_request"
  | Invalid_reference _ -> "invalid_skill_update_request"
  | Invalid_evidence _ -> "invalid_evidence"
  | Source_not_permitted _ -> "source_not_permitted"
;;

let request_error_message = function
  | Malformed message -> message
  | Invalid_reference message -> message
  | Invalid_evidence error -> Update.evidence_error_to_string error
  | Source_not_permitted source_id ->
    Printf.sprintf
      "A Keeper edits Skills in %s only; %s is the operator's"
      Update.default_source_id
      source_id
;;

let field_names =
  [ "package_id"
  ; "name"
  ; "expected_content_revision"
  ; "source_text"
  ; "evidence"
  ; "source_id"
  ]
;;

let evidence_strings items =
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | `String value :: rest -> loop (value :: acc) rest
    | _ :: _ -> Error (Malformed "evidence entries must be strings")
  in
  loop [] items
;;

let string_field fields name =
  match List.assoc_opt name fields with
  | Some (`String value) -> Ok value
  | Some _ -> Error (Malformed (name ^ " must be a string"))
  | None -> Error (Malformed (name ^ " is required"))
;;

let request ~config ~capability_surface ~keeper_name =
  ignore (config, capability_surface);
  let default_source = Update.default_source_id in
  function
  | `Assoc fields ->
    let known = List.for_all (fun (name, _) -> List.mem name field_names) fields in
    if not known
    then Error (Malformed "Expected package_id, name, expected_content_revision, source_text and evidence")
    else (
      let* package_id = string_field fields "package_id" in
      let* name = string_field fields "name" in
      let* expected_content_revision =
        string_field fields "expected_content_revision"
      in
      let* source_text = string_field fields "source_text" in
      let* source_id =
        match List.assoc_opt "source_id" fields with
        | None -> Ok default_source
        (* runtime.toml declares every source read-write for the operator, so
           the editor alone would not stop a Keeper here. *)
        | Some (`String value) when String.equal value default_source -> Ok value
        | Some (`String value) -> Error (Source_not_permitted value)
        | Some _ -> Error (Malformed "source_id must be a string")
      in
      match List.assoc_opt "evidence" fields with
      | Some (`List items) ->
        let* strings = evidence_strings items in
        let* evidence =
          Update.evidence_of_list strings
          |> Result.map_error (fun error -> Invalid_evidence error)
        in
        Update.request_of_parts
          ~actor:keeper_name
          ~source_id
          ~package_id
          ~name
          ~expected_content_revision
          ~source_text
          ~evidence:strings
        |> Result.map_error (fun message -> Invalid_reference message)
        |> Result.map (fun request -> (request, evidence))
      | _ -> Error (Malformed "an evidence list is required"))
  | _ -> Error (Malformed "Expected an object of Skill update arguments")
;;

let failure ~class_ ~effect_disposition ~code ~message fields =
  Keeper_tool_execution.failure_data
    ~class_
    ~effect_disposition
    ~message
    (`Assoc
       ([ "ok", `Bool false; "error", `String code; "message", `String message ]
        @ fields))
;;

let refusal_class_and_effect = function
  | Update.Request_refused -> Tool_result.Policy_rejection, Tool_result.Proven_pre_effect
  | Update.Reference_stale -> Tool_result.Policy_rejection, Tool_result.Proven_pre_effect
  | Update.Source_unavailable -> Tool_result.Dependency_unavailable, Tool_result.Proven_pre_effect
  | Update.Write_outcome_unknown -> Tool_result.Runtime_failure, Tool_result.Effect_outcome_unknown
;;

let audit_fields = function
  | Update.Audit_call_returned -> [ "audit_status", `String "audit_call_returned" ]
  | Update.Audit_unconfirmed -> [ "audit_status", `String "unconfirmed" ]
;;

let previous_fields = function
  | None -> []
  | Some (previous : Update.previous_body) ->
    [ "previous_content_revision", `String previous.content_revision
    ; "previous_body_path", `String previous.path
    ]
;;

let current_fields = function
  | None -> []
  | Some (current : Update.current_document) ->
    [ "current_content_revision", `String current.content_revision
    ; "current_source_text", `String current.source_text
    ]
;;

let handle ~descriptors ~capability_surface ~config ~keeper_name ~args =
  match request ~config ~capability_surface ~keeper_name args with
  | Error error ->
    failure
      ~class_:Tool_result.Policy_rejection
      ~effect_disposition:Tool_result.Proven_pre_effect
      ~code:(request_error_code error)
      ~message:(request_error_message error)
      []
  | Ok (request, _evidence) ->
    let reference = request.Update.reference in
    let identity =
      [ ( "package_id"
        , `String
            (Skill_reference.identity_package_id_to_string
               reference.Skill_reference.identity) )
      ; ( "source_id"
        , `String
            (Skill_reference.identity_source_id_to_string
               reference.Skill_reference.identity) )
      ; ( "expected_content_revision"
        , `String
            (Skill_reference.content_revision_to_string
               reference.Skill_reference.content_revision) )
      ; "source_sha256"
        , `String
            Agent_core_sha256.(digest_string request.Update.source_text |> to_hex)
      ]
    in
    let editing =
      match
        Keeper_skill_catalog.validate_authored_source ~descriptors
          ~directory:(Skill_reference.package_id_to_string reference.identity.package_id)
          request.Update.source_text
      with
      | Ok _ -> (Atomic.get Workspace_hooks.keeper_skill_update_fn) config request
      | Error error ->
        let code, message =
          match error with
          | Keeper_skill_catalog.Source_too_large { bytes; max_bytes } ->
            ( "source_too_large"
            , Printf.sprintf "Skill source is %d bytes; maximum is %d bytes"
                bytes max_bytes )
          | Invalid_document error ->
            Keeper_skill_catalog.error_code error, Keeper_skill_catalog.error_to_string error
        in
        Error
          (Update.Refused
             { code
             ; message
             ; cause = Update.Request_refused
             ; audit = None
             ; current = None
             ; previous = None
             })
    in
    match editing with
    | Ok { Update.update = Updated_and_published { reference; snapshot_revision; kind; diagnostics }; audit; previous } ->
      Keeper_tool_execution.success_data
        (`Assoc
            (identity @ audit_fields audit @ previous_fields previous
             @ [ "ok", `Bool true
               ; "status", `String "updated_and_published"
               ; "reference", Skill_reference.to_yojson reference
               ; "snapshot_revision", `String snapshot_revision
               ; "kind", `String (Update.skill_kind_to_string kind)
               ; "diagnostics", `List (List.map (fun value -> `String value) diagnostics)
               ]))
    | Ok { Update.update = Unchanged { reference; snapshot_revision; kind; diagnostics }; audit; previous = _ } ->
      (* Nothing was written: the replacement matched the file byte for byte.
         Saying so is the point — a Keeper that re-sends its own text learns
         the edit is already in place instead of hunting a failure. *)
      Keeper_tool_execution.success_data
        (`Assoc
            (identity @ audit_fields audit
             @ [ "ok", `Bool true
               ; "status", `String "unchanged"
               ; "reference", Skill_reference.to_yojson reference
               ; "snapshot_revision", `String snapshot_revision
               ; "kind", `String (Update.skill_kind_to_string kind)
               ; "diagnostics", `List (List.map (fun value -> `String value) diagnostics)
               ; ( "message"
                 , `String
                     "The file already held exactly this text, so no write happened." )
               ]))
    | Ok { Update.update = Updated_but_unpublished { reference; reason; kind; diagnostics }; audit; previous } ->
      failure
        ~class_:Tool_result.Runtime_failure
        ~effect_disposition:Tool_result.Proven_post_effect
        ~code:"updated_but_unpublished"
        ~message:reason
        (identity @ audit_fields audit @ previous_fields previous
         @ [ "status", `String "updated_but_unpublished"
           ; "reference", Skill_reference.to_yojson reference
           ; "reason", `String reason
           ; "kind", `String (Update.skill_kind_to_string kind)
           ; "diagnostics", `List (List.map (fun value -> `String value) diagnostics)
           ])
    | Error Update.Not_installed ->
      failure
        ~class_:Tool_result.Dependency_unavailable
        ~effect_disposition:Tool_result.Proven_pre_effect
        ~code:"skill_update_not_installed"
        ~message:"Skill editing is not installed in this process"
        identity
    | Error (Update.Refused { code; message; cause; audit; current; previous }) ->
      let class_, effect_disposition = refusal_class_and_effect cause in
      let audit_fields = match audit with None -> [] | Some value -> audit_fields value in
      failure ~class_ ~effect_disposition ~code ~message
        (identity @ audit_fields @ current_fields current @ previous_fields previous)
;;
