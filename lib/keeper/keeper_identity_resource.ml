(** See keeper_identity_resource.mli. *)

module Tools = Keeper_identity_tools

type call = {
  provider : string;
  account : string option;
      (** The name the call gave, if any. Which names are this Keeper's to
          use is decided when the call is admitted. *)
  read : Tools.read;
}

let string_field (fields : (string * Yojson.Safe.t) list) (name : string) =
  match List.assoc_opt name fields with
  | Some (`String value) when String.trim value <> "" -> Ok (Some value)
  | Some (`String _) -> Error (Printf.sprintf "%s must not be blank" name)
  | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _) ->
    Error (Printf.sprintf "%s must be a string" name)
  | None -> Ok None
;;

let required (fields : (string * Yojson.Safe.t) list) (name : string) =
  match string_field fields name with
  | Ok (Some value) -> Ok value
  | Ok None -> Error (Printf.sprintf "%s is required" name)
  | Error message -> Error message
;;

(* Which read a call asks for, once its strings are known to be strings. *)
let call_of ~provider ~account ~action ~uri =
  match action, uri with
  | "read", Some uri -> Ok { provider; account; read = Tools.Read_document { uri } }
  | "read", None ->
    Error
      "uri is required with action read: the document's address, such as \
       skill://figma/figma-use/SKILL.md"
  | "list", None -> Ok { provider; account; read = Tools.List_documents }
  | "list", Some _ -> Error "uri is given with action list, which takes no address"
  | other, _ -> Error (Printf.sprintf "action must be read or list, not %S" other)
;;

(* The arguments, strictly. An unknown field, a field given twice, a [uri]
   with [list] or a [read] without one is refused before any service is
   asked, so the model learns the shape from the refusal and not from a
   request sent with another meaning. *)
let request (args : Yojson.Safe.t) : (call, string) result =
  match args with
  | `Assoc fields ->
    let keys = List.map fst fields in
    if List.length keys <> List.length (List.sort_uniq String.compare keys)
    then Error "keeper_identity_resource takes each argument once"
    else
      (match
         List.filter
           (fun (key, _) -> not (List.mem key [ "provider"; "action"; "uri"; "account" ]))
           fields
       with
       | (key, _) :: _ ->
         Error (Printf.sprintf "keeper_identity_resource takes no %s argument" key)
       | [] ->
         let open Result.Syntax in
         let* provider = required fields "provider" in
         let* action = required fields "action" in
         let* account = string_field fields "account" in
         let* uri = string_field fields "uri" in
         call_of ~provider ~account ~action ~uri)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error "keeper_identity_resource takes an object"
;;

(* A call this Keeper cannot make as it stands. Nothing was sent. *)
let refused message =
  Keeper_tool_execution.failure ~class_:Tool_result.Policy_rejection
    ~effect_disposition:Tool_result.Proven_pre_effect message
;;

(* Why a failed read failed, in the classes a tool execution knows. The
   projection already said whether the same call can answer later. masc's own
   refusal is a policy rejection. What the service or the way to it did is a
   runtime failure or a dependency that did not answer, as it is for a tool
   call ({!Keeper_identity_gate.call_failure_class}). The two share one error
   class, so the read error is kept and read here, not inferred from that. *)
let failure_class (read_error : Tools.read_error) =
  match read_error with
  | Tools.Read_refused _ -> Tool_result.Policy_rejection
  | Tools.Read_unavailable _ -> Tool_result.Dependency_unavailable
  | Tools.Read_failed _ -> Tool_result.Runtime_failure
;;

(* A projected read as a tool execution. The model reads the blocks. The
   row, the telemetry and anything that prints a stage's result read
   [raw_output]: it is the same text with what the service addressed to the
   assistant alone removed, so a person reads there what a person may. Every
   failure proves no effect: a read changes nothing on the service.
   [read_error] is the read's own failure when it had one; a document that
   came back and could not be kept has none, and that is a runtime failure. *)
let execution ~retained ~read_error (projection : Tools.call_projection) =
  let person text = Keeper_mcp_view.observed_text ~recorded:text projection.Tools.shared_view in
  let execution =
    match projection.Tools.tool_result with
    | Ok output ->
      Keeper_tool_execution.success_with_blocks
        ~content_blocks:output.Agent_core.Types.content_blocks
        (person output.Agent_core.Types.content)
    | Error error ->
      let class_ =
        match read_error with Some read_error -> failure_class read_error | None -> Tool_result.Runtime_failure in
      Keeper_tool_execution.failure ~class_
        ~effect_disposition:Tool_result.Proven_pre_effect (person error.Agent_core.Types.message)
  in
  let execution =
    match projection.Tools.model_artifact with
    | None -> execution
    | Some reference -> Keeper_tool_execution.with_model_artifact reference execution
  in
  Keeper_tool_execution.with_retained_artifacts !retained execution
;;

let handle ~(config : Workspace.config) ~keeper_name ?transports ?clock ~inline_ceiling_bytes ~args () =
  let base_path = config.Workspace.base_path in
  let admitted =
    let open Result.Syntax in
    let* call = request args in
    (* Which of an attached service's tools the profile keeps is read from
       the Keeper's file only when a read depends on it: the same selection
       the turn applies to what the services offered. *)
    let kept offered =
      Result.map_error
        (fun error ->
           Printf.sprintf "cannot read which attached tools %s's profile keeps: %s" keeper_name
             (Keeper_types_profile.keeper_toml_load_error_to_string error))
        (Result.map
           (fun profile -> (Keeper_identity_tool_allow.apply ~allow:profile.Keeper_types_profile.attached_tool_allow offered).Keeper_identity_tool_allow.kept)
           (Keeper_types_profile.load_keeper_profile_defaults_result_for_base_path ~base_path
              keeper_name))
    in
    let* choice, provider =
      Tools.read_admission ~base_path ~keeper_name ~kept ~provider_id:call.provider in
    let* account = Tools.account_named_by choice call.account in
    let* transports = Tools.read_transports ?transports ?clock () in
    Ok (provider, account, transports, call.read)
  in
  match admitted with
  | Error message -> refused message
  | Ok (provider, account, transports, read) ->
    let retained = ref [] in
    let answer = Tools.run_read ~transports ~config ~keeper_name ~provider ~account read () in
    let read_error = match answer with Error read_error -> Some read_error | Ok _ -> None in
    answer
    |> Tools.tool_result_of_read ~base_path ~inline_ceiling_bytes:(inline_ceiling_bytes ())
         ~retain_artifacts:(fun roots -> retained := roots)
    |> execution ~retained ~read_error
;;
