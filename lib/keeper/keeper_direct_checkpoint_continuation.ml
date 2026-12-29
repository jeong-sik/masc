open Result.Syntax
module Owner = Keeper_owner_registry
module Checkpoint = Keeper_checkpoint_store
module Snapshot = Keeper_repetition_snapshot
module Semantic = Keeper_semantic_execution
module Native = Keeper_official_client_session_store
module Continued = Keeper_continued_history

type authority = Agent_core of Keeper_turn_history.installed | Official_client of Semantic.official_client_checkpoint
type admission = { authority : authority; observed : Semantic.gate_checkpoint }
let installed admission = match admission.authority with Agent_core installed -> Some installed | Official_client _ -> None
let official_client admission = match admission.authority with Official_client checkpoint -> Some checkpoint | Agent_core _ -> None
let official_client_original_turn admission = match admission.observed with
  | Semantic.Official_client checkpoint -> Some checkpoint | Semantic.Agent_core _ -> None
let official_resume_message ~operation_id =
  Prompt_registry.render_prompt_template Prompt_names.keeper_official_client_resume
    [ "operation_id", Keeper_chat_operation.Operation_id.to_string operation_id ]

(* Queued steering may have advanced this same conversation, and a receipt can
   be read in any later turn of it. Another client thread never takes its
   place. *)
let prepare_official_resume ~(observed : Semantic.official_client_checkpoint) ~expected =
  Native.resume_place ~rule:Keeper_receipt_wait_state_laws.Place.At_the_latest_turn
    ~checkpoint:observed ~expected ~client_kind:observed.client_kind
    ~runtime_id:observed.runtime_id ~tool_surface_sha256:observed.tool_surface_sha256
  |> Result.map (fun turn_id -> { observed with Semantic.turn_id })
  |> Result.map_error (fun why -> why ^ ". Send the request again.")
let owner result = Result.map_error Owner.command_error_to_string result
let validate_scope ~operation_id context =
  let* frame = Keeper_repetition_scope.load context
    |> Result.map_error Snapshot.error_to_string in
  match Snapshot.active frame with
  | Some scope when Keeper_execution_scope_id.equal scope
      (Keeper_execution_scope_id.direct_operation operation_id) -> Ok frame
  | Some _ | None -> Error "checkpoint does not own the original direct operation"

let refusal = function
  | Continued.Current_unavailable _ -> "current canonical checkpoint is unavailable"
  | Continued.Stopped_at_unavailable _ -> "original cooperative checkpoint is unavailable or invalid"
  | Continued.Not_continued -> "current history does not retain the original input and completed effects"
  | Continued.Scope_unrestored error -> Snapshot.error_to_string error

let load ~base_path ~keeper_name ~operation_id ~session_dir ~session_id ~from =
  let* pending = Owner.direct_checkpoint ~base_path ~keeper_name ~operation_id |> owner in
  match pending with
  | None -> Ok None
  | Some (Semantic.Official_client observed) ->
    (* A turn on another runtime meanwhile leaves this one's session retained,
       also when a server stop cut that turn. *)
    let* expected =
      Native.load_reconciled_for_runtime ~base_path ~keeper_name ~client_kind:observed.client_kind
        ~runtime_id:observed.runtime_id ~current_owner_epoch:(Native.process_epoch ())
        ~required_at:(Time_compat.now ())
      |> Result.map_error Agent_core.Error.to_string in
    let* checkpoint = prepare_official_resume ~observed ~expected in
    Ok (Some { authority = Official_client checkpoint; observed = Semantic.Official_client observed })
  | Some (Semantic.Agent_core observed) ->
    let original_session_dir = Filename.concat (Filename.dirname session_dir)
      (Keeper_id.Trace_id.to_string observed.trace_id) in
    let* original = Checkpoint.load_retained_exact_head ~session_dir:original_session_dir ~reference:observed
      |> Result.map_error (fun error -> refusal (Continued.Stopped_at_unavailable error)) in
    let* scope = validate_scope ~operation_id original.Checkpoint.retained_context in
    let* continued = Continued.read ~session_dir ~session_id ~from ~operation_id
        ~stopped_in:original_session_dir ~stopped_at:original ~scope
      |> Result.map_error refusal in
    (* Newer user steering remains in canonical history. Restore execution
       ownership without appending the original input or replaying tool calls. *)
    let* installed = Continued.install ~keeper_name ~session_dir ~adds:[] continued
      |> Result.map_error (fun _ -> "cooperative continuation admission is not durably confirmed") in
    Ok (Some { authority = Agent_core installed; observed = Semantic.Agent_core observed })

let consume ~base_path ~keeper_name ~operation_id admission =
  Owner.resume_direct_checkpoint ~base_path ~keeper_name ~operation_id
    ~observed:admission.observed |> owner

let defer ~base_path ~keeper_name ~operation_id ~session_dir ~session_id ~history ~receipt_waits =
  let* expected_session_id = Keeper_id.Trace_id.of_string session_id in
  (* A tail turn's reference is its whole history's, from the tail's read
     proof, so it names what the canonical holds. *)
  let* produced = Keeper_turn_history.exact_snapshot ~expected_session_id history
    |> Result.map_error (fun _ -> "producer returned an invalid cooperative checkpoint") in
  let* snapshot = Keeper_turn_history.load_last_turn_snapshot ~session_dir ~session_id
    |> Result.map_error (fun _ -> "cooperative checkpoint is unavailable or invalid") in
  let reference = Keeper_turn_history.snapshot_reference snapshot in
  let* () = if Keeper_checkpoint_ref.equal (Keeper_turn_history.snapshot_reference produced) reference then Ok ()
    else Error "canonical checkpoint is not the checkpoint returned by this turn" in
  let canonical = Keeper_turn_history.checkpoint (Keeper_turn_history.snapshot_history snapshot) in
  let* _ = validate_scope ~operation_id canonical.Agent_core.Checkpoint.context in
  let* () = Keeper_turn_history.retain ~session_dir snapshot
    |> Checkpoint.require_confirmed_installation
    |> Result.map ignore
    |> Result.map_error (fun _ -> "cooperative checkpoint retention is not durably confirmed") in
  let* operation = Owner.exact_operation ~base_path ~keeper_name operation_id |> owner in
  match operation with
  | None -> Error "direct operation disappeared before cooperative deferral"
  | Some operation -> Owner.defer_direct_checkpoint ~base_path ~keeper_name ~operation_id
      ~execution_digest:operation.execution_digest ~checkpoint:(Semantic.Agent_core reference)
      ~receipt_waits
      |> owner |> Result.map (fun _ -> ())

let defer_official ~base_path ~keeper_name ~operation_id ~(settled_session : Native.t) ~frame ~receipt_waits =
  let* checkpoint = match settled_session.phase, Snapshot.active frame with
    | Native.Settled { session_id; turn_id }, Some scope
      when Keeper_execution_scope_id.equal scope (Keeper_execution_scope_id.direct_operation operation_id) ->
        Ok { Semantic.client_kind = settled_session.client_kind; runtime_id = settled_session.runtime_id;
          session_id; turn_id; tool_surface_sha256 = settled_session.tool_surface_sha256; frame }
    | (Native.Ready | Native.Start _ | Native.Active _ | Native.Turn_inflight _
      | Native.Recovery_required _ | Native.Settled _), (Some _ | None) ->
      Error "official cooperative yield has no settled authority for the original operation" in
  let* current = Native.load ~base_path ~keeper_name |> Result.map_error Native.read_error_to_string in
  let* () = match current with
    | Some current when current = settled_session -> Ok ()
    | Some _ | None -> Error "official-client settlement changed before cooperative retention" in
  let* operation = Owner.exact_operation ~base_path ~keeper_name operation_id |> owner in
  match operation with
  | None -> Error "direct operation disappeared before official cooperative deferral"
  | Some operation -> Owner.defer_direct_checkpoint ~base_path ~keeper_name ~operation_id
      ~execution_digest:operation.execution_digest ~checkpoint:(Semantic.Official_client checkpoint)
      ~receipt_waits
      |> owner |> Result.map (fun _ -> ())

module For_testing = struct
  let prepare_official_resume = prepare_official_resume
end

let wait_preparation ~base_path ~keeper_name ~operation_id ~execution_digest ~failure admission =
  Owner.wait_direct_preparation ~base_path ~keeper_name ~operation_id ~execution_digest
    ~observed:admission.observed ~failure |> owner |> Result.map (fun _ -> ())
