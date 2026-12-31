module AC = Patchbay_addon_chain
module FC = Patchbay_first_class
module S = Patchbay_signal
module Store = Lane_addon_store
module Types = Lane_addon_types

type failure = Absent of string | Unreadable of string

open Result.Syntax
let absent result = Result.map_error (fun detail -> Absent detail) result
let unreadable result = Result.map_error (fun detail -> Unreadable detail) result

(* The result the worker confirmed for the request this event closes. The
   receipt names the instance the request was fixed to, and that instance's
   own record of the request holds the result. *)
let action_result ~(config : Workspace.config) ~event_id
    (pointer : FC.payload_ref) =
  let* request_id = absent (AC.request_of_completed_event ~event_id) in
  let* receipt =
    unreadable
      (AC.read_receipt ~masc_dir:(Workspace.masc_dir config) ~request_id)
  in
  match receipt with
  | None -> Error (Absent "no receipt names the action's request")
  | Some (receipt : AC.chain_receipt) -> (
      let* () =
        match receipt.phase with
        | AC.Settled_pending_emit
            { outcome = AC.Action_confirmed { result_revision_digest }
            ; settled_at = _
            }
        | AC.Emitted (AC.Action_confirmed { result_revision_digest }) ->
            if String.equal result_revision_digest pointer.revision_digest then
              Ok ()
            else Error (Absent "the action was confirmed at another revision")
        | AC.Preparing_dispatch | AC.Dispatched_to_worker
        | AC.Settled_pending_emit
            { outcome = AC.Action_aborted { reason = _ }; settled_at = _ }
        | AC.Emitted (AC.Action_aborted { reason = _ }) ->
            Error (Absent "the action has no confirmed result")
      in
      let expected =
        AC.make_action_completed_ref ~run_id:receipt.run_id
          ~installation_id:receipt.installation_id
          ~action_id:receipt.action_id
          ~revision_digest:pointer.revision_digest
      in
      if not (FC.equal_payload_ref expected pointer) then
        Error (Absent "the receipt is for another Add-on action")
      else
        let* retained =
          unreadable
            (Store.load_action (Store.of_config config)
               ~instance_id:receipt.instance_id ~request_id)
        in
        match retained with
        | None -> Error (Absent "the worker's record of the action is gone")
        | Some json -> (
            (* The publisher hashed the result as Lane's decoder returns it.
               A worker may have written the object's keys in another order,
               so the record is decoded and encoded again before it is
               compared. *)
            let* worker = unreadable (Lane_addon_action.of_json json) in
            if
              not
                (String.equal worker.requester
                   Lane_addon_action_dispatch.patchbay_action_requester)
            then
              Error
                (Unreadable "the worker's record belongs to another requester")
            else
              let* state =
                unreadable
                  (AC.decode_lane_action_receipt
                     ~expected_instance_id:receipt.instance_id
                     ~expected_request_id:request_id
                     (Lane_addon_action.to_json worker))
              in
              match state with
              | AC.Worker_confirmed { result_json; result_revision_digest }
                when String.equal result_revision_digest
                       pointer.revision_digest ->
                  Ok result_json
              | AC.Worker_confirmed _ | AC.Worker_queued | AC.Worker_running
              | AC.Worker_failed_before_effect _ | AC.Worker_outcome_unknown _
                ->
                  Error
                    (Absent
                       "the worker holds no confirmed result at this revision")))

(* The commit of [instance_id] at [revision], among those its binding says
   are committed. One commit has one revision, so the first match is the
   only one. *)
let commit_at ~instance_id ~through ~revision =
  let rec down seq =
    if seq < 1 then None
    else if String.equal (AC.observation_revision ~instance_id ~seq) revision
    then Some seq
    else down (seq - 1)
  in
  down through

let field fields key =
  match
    List.filter
      (fun (name, (_ : Yojson.Safe.t)) -> String.equal name key)
      fields
  with
  | [ (_, value) ] -> Ok value
  | [] | _ :: _ :: _ -> Error ("the Lane binding has no single field " ^ key)

let object_field fields key =
  let* value = field fields key in
  match value with
  | `Assoc members -> Ok members
  | _ -> Error ("the Lane binding's " ^ key ^ " is not an object")

let string_field fields key =
  let* value = field fields key in
  match value with
  | `String text -> Ok text
  | _ -> Error ("the Lane binding's " ^ key ^ " is not a string")

(* The Add-on a binding's instance belongs to. *)
let owner fields =
  let* run_id = string_field fields "run_id" in
  let* configuration = object_field fields "configuration" in
  let* installation_id = string_field configuration "id" in
  Ok (run_id, installation_id)

type located = {
  binding : Yojson.Safe.t;
  instance_id : string;
  seq : int;
  fields : (string * Yojson.Safe.t) list;
}

(* The commit [revision] names among the instances of the Add-on. An Add-on
   attached again has one binding per instance. Also answers the bindings
   whose owner could not be told: one of them may hold the commit. *)
let locate ~run_id ~installation_id ~revision records =
  let rec scan unread = function
    | [] -> (None, List.rev unread)
    | (path, binding) :: rest -> (
        let read =
          let* instance_id, through, fields = Store.binding_sequence binding in
          let* owner = owner fields in
          Ok (instance_id, through, fields, owner)
        in
        match read with
        | Error detail -> scan ((path ^ ": " ^ detail) :: unread) rest
        | Ok (instance_id, through, fields, (run, installation)) ->
            if
              String.equal run run_id
              && String.equal installation installation_id
            then
              match commit_at ~instance_id ~through ~revision with
              | Some seq ->
                  (Some { binding; instance_id; seq; fields }, List.rev unread)
              | None -> scan unread rest
            else scan unread rest)
  in
  scan [] records

(* The rows of one commit that the output's port selects. The binding names
   the port's selection and the byte limit of a record. A record's sources
   may hold a worker's private arguments and are not read. *)
let observation ~(config : Workspace.config) ~run_id ~installation_id
    ~output_id (pointer : FC.payload_ref) =
  let expected =
    AC.make_observation_output_ref ~run_id ~installation_id ~output_id
      ~revision_digest:pointer.revision_digest
  in
  if not (FC.equal_payload_ref expected pointer) then
    Error (Absent "the pointer names another Add-on output")
  else
    let store = Store.of_config config in
    let inventory = Store.binding_inventory ~root:(Store.root store) in
    match
      locate ~run_id ~installation_id ~revision:pointer.revision_digest
        inventory.records
    with
    | None, unread -> (
        match (inventory.issues, unread) with
        | [], [] when inventory.complete ->
            Error (Absent "no instance of the Add-on committed this revision")
        | (path, detail) :: _, (_ : string list) ->
            Error (Unreadable (path ^ ": " ^ detail))
        | [], detail :: _ -> Error (Unreadable detail)
        | [], [] -> Error (Unreadable "the Lane bindings were not read whole"))
    | Some { binding; instance_id; seq; fields }, (_ : string list) ->
        let* () =
          unreadable
            (Lane_addon_retained_binding.authorize_retained_read
               ~bindings:(List.map snd inventory.records)
               ~access:Lane_addon_sources.Operator_configuration
               ~keeper_caller:Keeper_access.Operator_keeper_turn binding
             |> Result.map_error Lane_addon_operation.error_to_string)
        in
        let* package = unreadable (object_field fields "package") in
        let* ports = unreadable (object_field package "outputs") in
        let* selection =
          unreadable
            (Result.bind (field ports output_id) Types.output_selection_of_json)
        in
        let* max_bytes = unreadable (Store.binding_reply_limit fields) in
        let* output =
          unreadable (Store.read_observation ~instance_id ~seq ~max_bytes store)
        in
        Ok (Types.output_to_json (Types.select_output ~instance_id selection output))

(* What the event is about, as far as this reader goes. *)
type subject =
  | Committed_output of {
      run_id : string;
      installation_id : string;
      output_id : string;
    }
  | Finished_action
  | Asked_output of {
      run_id : string;
      installation_id : string;
      output_id : string;
    }
  | Other_event

let from_addon (event : S.trigger_envelope) subject =
  match event.source with
  | FC.Mod_addon { run_id; installation_id } -> subject ~run_id ~installation_id
  | FC.Mod_keeper _ | FC.Mod_group _ | FC.Mod_goal _ | FC.Mod_tasks
  | FC.Mod_verifier | FC.Mod_panel _ | FC.Mod_board _ | FC.Mod_schedule _
  | FC.Mod_tool _ | FC.Mod_utility _ | FC.Mod_walk _ ->
      Other_event

let subject_of (event : S.trigger_envelope) =
  match event.fact with
  | S.Addon_action_completed { action_id = _ } -> Finished_action
  | S.Addon_output_committed { output_id } ->
      from_addon event (fun ~run_id ~installation_id ->
          Committed_output { run_id; installation_id; output_id })
  | S.Addon_exact_requested { output_id } ->
      from_addon event (fun ~run_id ~installation_id ->
          Asked_output { run_id; installation_id; output_id })
  | S.Tool_called _ | S.Tool_succeeded _ | S.Tool_failed _ | S.Turn_closed
  | S.Approval _ | S.Task_submitted | S.Task_created | S.Task_transitioned _
  | S.Goal_phase_changed _ | S.Goal_measured | S.Goal_criterion_reviewed
  | S.Verification_verdict _ | S.Schedule_tick _ | S.Group_all_idle
  | S.Board_post_published | S.Board_comment_published | S.Board_upvoted
  | S.Panel_settled | S.Panel_degraded | S.Walk_ended _ | S.Check_ended _
  | S.Connector_message _ | S.Connector_answer _ | S.Owner_mentioned _
  | S.Tool_input _ ->
      Other_event

type asked = {
  request : Lane_addon_exact.request;
  schema : Yojson.Safe.t;
}

let offload read =
  Eio_guard.run_in_systhread ~label:"patchbay-addon-evidence" read

let read ~config ~(event : S.trigger_envelope) pointer =
  match subject_of event with
  | Asked_output _ | Other_event -> Ok None
  | Finished_action ->
      offload (fun () ->
          action_result ~config ~event_id:event.event_id pointer)
      |> Result.map Option.some
  | Committed_output { run_id; installation_id; output_id } ->
      offload (fun () ->
          observation ~config ~run_id ~installation_id ~output_id pointer)
      |> Result.map Option.some

let read_exact_request ~config ~(event : S.trigger_envelope)
    (pointer : FC.payload_ref) =
  match subject_of event with
  | Committed_output _ | Finished_action | Other_event -> Ok None
  | Asked_output { run_id; installation_id; output_id } -> (
      let request_id = event.subject_key in
      let* retained =
        offload (fun () ->
            unreadable
              (Lane_addon_exact.retained_request
                 ~store:(Store.of_config config) ~declaration_id:installation_id
                 ~request_id))
      in
      match retained with
      | None -> Error (Absent "no request is kept under this id")
      | Some (request, digest) ->
          let expected =
            AC.make_exact_request_ref ~run_id ~installation_id ~request_id
              ~revision_digest:digest
          in
          let* () =
            if FC.equal_payload_ref expected pointer then Ok ()
            else Error (Unreadable "the pointer names another request")
          in
          let* declared =
            Lane_addon_inventory.exact_output_of_declaration ~config ~run_id
              ~installation_id ~output:output_id
            |> Option.to_result
                 ~none:
                   (Unreadable
                      ("no running instance of the Add-on declares the exact \
                        output " ^ output_id))
          in
          let* schema =
            unreadable (Lane_addon_exact.schema_for_request ~output:declared request)
          in
          Ok (Some { request; schema }))
