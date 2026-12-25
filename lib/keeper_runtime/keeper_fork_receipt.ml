module Owner = Keeper_event_queue_owner_lock
module Q = Keeper_event_queue
module State = Keeper_event_queue_state
module Arrivals = Set.Make (Int64)
module Verdict = Keeper_event_queue_transition_laws.Verdict
open Result.Syntax

let digest fields =
  let bytes = Yojson.Safe.to_string (`List (List.map (fun s -> `String s) fields)) in
  Agent_core_sha256.(to_hex (digest_string bytes))
;;

let key ~owner ~id =
  let keeper = Keeper_id.Keeper_name.to_string (Owner.keeper_name owner) in
  digest ["masc.keeper.fork-admission.v1";keeper;id]
;;

let path ~owner ~directory ~id =
  Filename.concat directory ("fork-admission-" ^ key ~owner ~id ^ ".sha256")
;;

let inspect ~owner ~directory (source : Q.stimulus) (event : Q.fork_completion) =
  let* () = Q.validate_fork_completion source in
  let key = key ~owner ~id:event.fk_id in
  let path = path ~owner ~directory ~id:event.fk_id in
  (* The source digest covers the receipt and destination. Neither a
     priority change nor a clock correction changes that destination. *)
  let immutable = State.source_snapshot_ref {source with urgency=Normal;arrived_at=0.} in
  let signature = digest [key;Agent_core_sha256.to_hex immutable] ^ "\n" in
  let* previous = Fs_compat.load_owned_regular_file ~ownership_root:(Owner.base_path owner) path
      |> Result.map_error Fs_compat.owned_regular_file_read_error_to_string in
  let evidence = match previous with
    | None -> Verdict.Absent
    | Some bytes -> Verdict.observe true (String.equal bytes signature) true in
  match evidence with
  | Absent -> Ok (path,signature,false)
  | Settled -> Ok (path,signature,true)
  | Pending | Conflict -> Error "conflicting fork handoff receipt"
;;

let previous state =
  Option.map (fun (r:State.transition_receipt) -> State.transition_source r.transition)
    (State.last_transition state)
;;

let consumed ~owner ~directory ~state ~source ~otherwise =
  match Q.fork_completion source with
  | None -> otherwise ()
  | Some event ->
    let* _,_,seen = inspect ~owner ~directory source event in
    match previous state with
    | Some prior when Option.exists (fun (c:Q.fork_completion) -> String.equal c.fk_id event.fk_id)
                         (Q.fork_completion prior) ->
      if Q.admission_identity_equal source prior then Ok true
      else Error "the retained fork receipt names another result"
    | None | Some _ -> Ok seen
;;

let validate_replacement ~current ~next =
  let previous = lazy (
    let by_arrival = Hashtbl.create 16 in
    List.iter (fun (prior:State.pending_selection) ->
      if Option.is_some (Q.fork_completion prior.source) then
        Hashtbl.replace by_arrival prior.arrival prior.source) (State.pending_selections current);
    by_arrival) in
  let preserves (entry:State.pending_selection) =
    Option.is_none (Q.fork_completion entry.source)
    || Option.exists (Q.admission_identity_equal entry.source)
         (Hashtbl.find_opt (Lazy.force previous) entry.arrival) in
  if Keeper_event_queue_transition_laws.Generation.retained preserves (State.pending_selections next)
  then Ok ()
  else Error "a fork must enter through exact, one-shot queue admission"
;;

let record ~owner ~directory source event =
  let* path,signature,seen = inspect ~owner ~directory source event in
  (* A previous attempt can have made the file visible without syncing
     the directory. A retry must finish that confirmation. *)
  if seen then Fs_compat.sync_file_and_parent_strict path
  else Fs_compat.save_file_atomic_strict path signature
;;

let record_all ~owner ~directory sources =
  let rec loop changed = function
    | [] -> Ok changed
    | source :: more ->
      match Q.fork_completion source with
      | None -> loop changed more
      | Some event ->
        let* () = record ~owner ~directory source event in
        loop true more
  in
  loop false sources
;;

let record_removed ~owner ~directory ~current ~next =
  let before = State.pending_selections current and after = State.pending_selections next in
  let is_fork (r : State.pending_selection) = Option.is_some (Q.fork_completion r.source) in
  if before == after || not (List.exists is_fork before) then Ok false
  else
    let retained = List.fold_left (fun acc (r : State.pending_selection) ->
        Arrivals.add r.arrival acc) Arrivals.empty after in
    List.filter_map (fun (r : State.pending_selection) ->
      if is_fork r && not (Arrivals.mem r.arrival retained) then Some r.source else None) before
    |> record_all ~owner ~directory
;;

let record_projected ~owner ~directory ~state (entry : State.outbox_entry) =
  (* Also preserve an older queue's last full witness before replacing it. *)
  record_all ~owner ~directory (List.rev_append (Option.to_list (previous state)) entry.stimuli)
;;
