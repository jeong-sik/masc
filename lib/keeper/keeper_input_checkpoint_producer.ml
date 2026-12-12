module Store = Keeper_checkpoint_store
module Registry = Keeper_owner_registry
open Result.Syntax

type t =
  { base_path : string; keeper_name : string; session_dir : string
  ; trace_id : Keeper_id.Trace_id.t; writer : Keeper_owner.input_checkpoint_writer
  ; allow_turn_reset : bool }

type error =
  | Owner_failed of Registry.command_error
  | Source_missing
  | Source_changed
  | Source_read_failed of Store.checkpoint_cas_error
  | Source_prefix_failed of Store.prefix_error
  | Snapshot_failed of Keeper_turn_history.snapshot_error
  | Retention_unconfirmed of Store.checkpoint_installation

let error_to_string = function
  | Owner_failed error -> Registry.command_error_to_string error
  | Source_missing -> "observed input owner requires its admitted source checkpoint"
  | Source_changed -> "admitted pending input differs from the retained input owner"
  | Source_read_failed (Store.Source_unavailable error) -> Store.checkpoint_ref_load_error_to_string error
  | Source_read_failed (Store.Source_changed _) -> "retained input checkpoint identity changed"
  | Source_read_failed (Store.Candidate_identity_invalid _ | Store.Candidate_session_mismatch _
      | Store.Candidate_turn_regressed _ | Store.Candidate_unencodable _
      | Store.Candidate_content_mismatch _ | Store.Candidate_not_after_base _
      | Store.Objects_not_installed _ | Store.Commit_not_installed _) ->
    "retained input checkpoint is unavailable"
  | Source_prefix_failed error -> Store.prefix_error_to_string error
  | Snapshot_failed error -> Keeper_turn_history.snapshot_error_to_string error
  | Retention_unconfirmed (Store.Installed _) -> "input checkpoint installed but its durability is unknown"
  | Retention_unconfirmed (Store.Not_installed _) -> "input checkpoint was not installed"

let same_pending left right = Option.equal
    (fun left right -> Yojson.Safe.equal
      (Agent_core.Agent_input_request.pending_to_json left)
      (Agent_core.Agent_input_request.pending_to_json right)) left right

(* The retained messages decoded and compared with the whole history's,
   when the stored chain does not show the prefix. A tail holds none of the
   messages before its base, so only its chain can show it; until S3d5 reads
   such a turn whole, it is refused. *)
let values_continue ~session_dir ~reference = function
  | Keeper_turn_history.Tail (_ : Store.tail) -> Ok false
  | Keeper_turn_history.Full (source : Agent_core.Checkpoint.t) ->
    let* snapshot = Store.load_retained_snapshot ~session_dir ~reference
      |> Result.map_error (fun error -> Source_read_failed error) in
    (match snapshot with
     | Store.Retained_current snapshot ->
       Ok (List_util.is_prefix ~equal:( = ) (Store.exact_snapshot_checkpoint snapshot).messages
             source.messages)
     | Store.Retained_superseded _ -> Ok false)

let prepare ~base_path ~keeper_name ~session_dir ~trace_id ~source =
  let* writer = Registry.begin_input_checkpoint ~base_path ~keeper_name ~trace_id
    |> Result.map_error (fun error -> Owner_failed error) in
  let* allow_turn_reset = match Keeper_owner.input_checkpoint_reference writer with
    | None -> Ok false
    | Some reference ->
      (* The retained head alone is read first: equal stored chains are the
         same stored bytes. Otherwise the retained messages are compared as
         values, as bytes another build wrote need not be this build's. For a
         whole history the value compare decides even when the stored chain
         cannot be read. *)
      let* retained = Store.load_retained_head ~session_dir ~reference
        |> Result.map_error (fun error -> Source_read_failed error) in
      match retained with
      | Store.Retained_current retained ->
        (match source with
         | None -> Error Source_missing
         | Some history ->
           let source = Keeper_turn_history.checkpoint history in
           if source.Agent_core.Checkpoint.session_id = Keeper_id.Trace_id.to_string trace_id
               && same_pending retained.retained_pending_input source.pending_input then
             let* continues =
               match
                 Keeper_turn_history.shows_prefix ~session_dir history
                   ~messages:retained.retained_messages ~chain:retained.retained_chain
               with
               | Ok true -> Ok true
               | Ok false -> values_continue ~session_dir ~reference history
               | Error error ->
                 (match history with
                  | Keeper_turn_history.Full (_ : Agent_core.Checkpoint.t) ->
                    values_continue ~session_dir ~reference history
                  | Keeper_turn_history.Tail (_ : Store.tail) -> Error (Source_prefix_failed error)) in
             if continues then Ok false else Error Source_changed
           else Error Source_changed)
      | Store.Retained_superseded { pending_input = Some _; _ } ->
        (match source with
         | None -> Error Source_missing
         | Some _ -> Error Source_changed)
      | Store.Retained_superseded { pending_input = None; _ } ->
        (match source with
         | None -> Ok true
         | Some history ->
           let source = Keeper_turn_history.checkpoint history in
           if source.Agent_core.Checkpoint.session_id = Keeper_id.Trace_id.to_string trace_id
               && Option.is_none source.pending_input then Ok true
           else Error Source_changed) in
  Ok {base_path;keeper_name;session_dir;trace_id;writer;allow_turn_reset}

(* A tail is retained as the whole history it continues; its reference comes
   from the tail's own read proof (Keeper_turn_history.exact_snapshot). *)
let retain t history =
  let* snapshot = Keeper_turn_history.exact_snapshot ~expected_session_id:t.trace_id history
    |> Result.map_error (fun error -> Snapshot_failed error) in
  Keeper_turn_history.retain ~session_dir:t.session_dir snapshot
  |> Store.require_confirmed_installation
  |> Result.map_error (fun outcome -> Retention_unconfirmed outcome)

let bind_retired_input_cut t ~cut ~seed ~operation_id ~execution_digest ~observed ~call =
  let* checkpoint=Keeper_input_history_cut.cut_checkpoint cut
    |> Result.map_error (fun _ -> Source_changed) in
  let* binding=Keeper_input_history_cut.bind_seed cut ~seed
    |> Result.map_error (fun _ -> Source_changed) in
  let* retained=retain t (Keeper_turn_history.Full checkpoint) in
  let* ()=if Keeper_checkpoint_ref.equal retained (Keeper_input_history_cut.checkpoint binding)
    then Ok () else Error Source_changed in
  let* writer=Registry.bind_retired_input_cut ~base_path:t.base_path ~keeper_name:t.keeper_name
    ~writer:t.writer ~operation_id ~execution_digest ~observed ~call ~cut:binding
    |> Result.map_error (fun error -> Owner_failed error) in
  Ok {t with writer;allow_turn_reset=false}

let publish_autonomous t history =
  let* checkpoint = retain t history in
  let* writer = Registry.advance_autonomous_input_checkpoint ~allow_turn_reset:t.allow_turn_reset
    ~base_path:t.base_path ~keeper_name:t.keeper_name ~writer:t.writer ~checkpoint
    |> Result.map_error (fun error -> Owner_failed error) in
  Ok {t with writer;allow_turn_reset=false}

let publish_direct t ~operation_id ~execution_digest ~call_id ~observed checkpoint =
  let* checkpoint = retain t (Keeper_turn_history.Full checkpoint) in
  let* writer = Registry.advance_direct_input_checkpoint ~allow_turn_reset:t.allow_turn_reset
    ~base_path:t.base_path ~keeper_name:t.keeper_name ~writer:t.writer
    ~operation_id ~execution_digest ~call_id ~observed ~checkpoint
    |> Result.map_error (fun error -> Owner_failed error) in
  Ok ({t with writer;allow_turn_reset=false}, checkpoint)
