module Q = Keeper_event_queue
module State = Keeper_event_queue_state
module Owner = Keeper_event_queue_owner_lock
module V = Keeper_event_queue_transition_laws.Verdict
module Board = Keeper_event_queue_transition_laws.BoardDelivery
module Arrivals = Set.Make (Int64)
open Result.Syntax

let digest fields =
  fields |> List.map (fun s -> `String s) |> (fun fields -> `List fields)
  |> Yojson.Safe.to_string |> Agent_core_sha256.digest_string |> Agent_core_sha256.to_hex

let board_attention (stimulus : Q.stimulus) =
  match stimulus.payload with
  | Q.Board_attention attention -> Some attention
  | Q.Board_routing_pending _ | Q.Board_signal _
  | Q.Bootstrap
  | Q.Fusion_completed _
  | Q.Schedule_due _
  | Q.Connector_attention _
  | Q.Hitl_resolved _
  | Q.Ask_answered _
  | Q.Completion_authority_rejected _
  | Q.Task_cancelled _
  | Q.Workspace_message _
  | Q.Delegate_completed _
  | Q.Composition_completed _
  | Q.Tool_result_ready _ | Q.Owned_job_completed _ | Q.Check_run_finished _ | Q.Fork_completed _
  | Q.Task_outcome _
  | Q.Patchbay_event _ ->
    None
;;

(* Match the queue's Board identity. Arrival and mutable wake priority
   cannot change a producer replay. Display fields on a comment/edit and
   the audience on the first admitted row remain owned by that row. *)
let fingerprint (source : Q.stimulus) (attention : Q.board_attention) =
  let zero t = if Float.equal t 0. then 0. else t in
  let audience = Q.Audience_discoverable in
  let minimal kind : Q.board_stimulus =
    { kind; author = ""; title = ""; content = ""; hearth = None; updated_at = None; audience } in
  let signal = attention.signal in
  let signal = match signal.kind with
    | Comment_added { comment_id; _ } -> minimal (Comment_added { comment_id; parent_id = None })
    | Post_updated { content_updated_at } ->
      minimal (Post_updated { content_updated_at = zero content_updated_at })
    | Post_created | Reaction_changed _ | Vote_cast _ ->
      { signal with audience; updated_at = Option.map zero signal.updated_at } in
  let normalized = State.source_snapshot_ref
      { source with urgency = Q.Normal; arrived_at = 0.;
                    payload = Q.Board_attention { attention with signal } } in
  if Keeper_event_queue_time.finite source then normalized
  else digest [ "masc.keeper.board-admission.invalid-clock.v1"; normalized ]

let identity source =
  Option.map (fun (item : Q.board_attention) ->
    item.candidate_id, fingerprint source item) (board_attention source)

let key owner candidate_id =
  digest [ "masc.keeper.board-admission.v1";
           Keeper_id.Keeper_name.to_string (Owner.keeper_name owner); candidate_id ]

let path ~owner ~directory ~candidate_id =
  Filename.concat directory ("board-admission-" ^ key owner candidate_id ^ ".sha256")

let receipt ~owner ~directory source (attention : Q.board_attention) =
  let path = path ~owner ~directory ~candidate_id:attention.candidate_id in
  let key = key owner attention.candidate_id in
  let signature = digest [ key; fingerprint source attention ] ^ "\n" in
  let+ stored =
    Fs_compat.load_owned_regular_file ~ownership_root:(Owner.base_path owner) path
    |> Result.map_error Fs_compat.owned_regular_file_read_error_to_string in
  let evidence = match stored with
    | None -> V.Absent
    | Some bytes -> V.observe true (String.equal bytes signature) true in
  path, signature, evidence

let record ~owner ~directory (source : Q.stimulus) =
  match board_attention source with
  | Some attention ->
    let* path, signature, prior = receipt ~owner ~directory source attention in
    (match prior with
     | V.Absent ->
       (* An upgrade can recover a retained receipt before the first local snapshot. *)
       let* () =
         try Ok (Fs_compat.mkdir_p directory) with
         | Eio.Cancel.Cancelled _ as exn -> raise exn
         | exn -> Error (Printexc.to_string exn) in
       Fs_compat.save_file_atomic_strict path signature
     | V.Settled -> Fs_compat.sync_file_and_parent_strict path
     | V.Pending | V.Conflict -> Error "conflicting Board admission receipt")
  | None -> Ok ()

(* An interrupted snapshot write may leave both the receipt and the
   original selection. A new priority or a later deferral preserves the
   same local arrival. Only a removal needs a durable witness. *)
let record_removed ~owner ~directory ~current ~next =
  let before = State.pending_selections current in
  let after = State.pending_selections next in
  let is_board (entry : State.pending_selection) = Option.is_some (board_attention entry.source) in
  if before == after || not (List.exists is_board before) then Ok false
  else
    let remaining = List.fold_left (fun seen (entry : State.pending_selection) ->
        Arrivals.add entry.arrival seen) Arrivals.empty after in
    let rec loop removed = function
      | [] -> Ok removed
      | (entry : State.pending_selection) :: rest ->
        if Arrivals.mem entry.arrival remaining || not (is_board entry)
        then loop removed rest
        else
          let* () = record ~owner ~directory entry.source in
          loop true rest in
    loop false before

let classify ~owner ~directory ~event_id (source : Q.stimulus) state =
  match board_attention source with
  | Some attention when event_id <> "" && String.equal attention.candidate_id event_id
                        && Keeper_event_queue_time.finite source ->
    let* path, _, digest = receipt ~owner ~directory source attention in
    let add terminal acc (candidate : Q.stimulus) =
      match board_attention candidate with
      | Some item when String.equal item.candidate_id event_id ->
        let exact = Keeper_event_queue_time.finite candidate
                    && Q.stimulus_identity_equal source {candidate with urgency = source.urgency} in
        V.combine acc (V.observe true exact terminal)
      | Some _ | None -> acc in
    let live = List.fold_left (fun acc (entry : State.pending_selection) ->
        add false acc entry.source) V.Absent (State.pending_selections state) in
    let history = List.fold_left (fun acc (entry : State.outbox_entry) ->
        List.fold_left (add true) acc entry.stimuli) digest (State.transition_outbox state) in
    let retired = match State.last_transition state with
      | None -> history
      | Some last -> add true history (State.transition_source last.transition) in
    let action = Board.route live retired in
    (* A prior rename may have succeeded just before a parent sync failed.
       The queue's durability cache does not certify the separate digest. *)
    let+ () = match action, digest with
      | V.Confirm, V.Settled -> Fs_compat.sync_file_and_parent_strict path
      | V.Confirm, (V.Absent | V.Pending | V.Conflict)
      | (V.Withhold | V.Insert | V.Resume), _ -> Ok () in
    action
  | Some _ | None -> Ok V.Withhold
