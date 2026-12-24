module Atom = Keeper_compaction_atom
module Host = Keeper_official_client_host
module Hydrate = Keeper_canonical_hydrate
module Store = Keeper_canonical_turn_store

type handoff =
  { turns : Agent_core.Types.message list
    (* The turn's System context and the summary, which every range keeps,
       then the turns after the summary. *)
  ; nudges : Agent_core.Types.message list
  }

type t =
  | From_turn of Agent_core.Types.message list
  | From_handoff of handoff

let messages = function
  | From_turn messages -> messages
  | From_handoff { turns; nudges } -> turns @ nudges
;;

let is_system_context (message : Agent_core.Types.message) =
  message.role = Agent_core.Types.System || Host.is_carried_on_resume message
;;

(* The System context goes with every start. A context row of an older turn is
   part of that turn's conversation, which the handoff list has its own rows
   for. *)
let goes_with_every_start (message : Agent_core.Types.message) =
  is_system_context message
  && message.origin <> Agent_core.Types.Historical_system_context
;;

(* What the turn's hooks appended to its conversation. *)
let nudges_after ~initial messages =
  let conversation = List.filter (fun message -> not (is_system_context message)) in
  List.drop (List.length (conversation initial)) (conversation messages)
;;

let warn_unread ~keeper_id error =
  Log.Keeper.warn
    ~keeper_name:keeper_id
    "ACP start leaves out the canonical turn store, which cannot be read: %s"
    (Store.store_error_to_string error)
;;

(* The turn's list with the stored turns it lacks. A list that holds only the
   end of the history may not tell which those are. The messages before it are
   then read back for the answer: the turn has composed its request, so it
   cannot load its history again. *)
let with_missing_turns ~keepers_dir ~keeper_id ~history_front messages =
  let of_the_whole reason =
    match Keeper_turn_history.whole history_front messages with
    | Ok existing_messages -> Hydrate.missing_turns ~keepers_dir ~keeper_id ~existing_messages
    | Error error ->
      Log.Keeper.warn
        ~keeper_name:keeper_id
        "ACP start leaves out the canonical turn store: %s, and the messages before the \
         turn's list were not read: %s"
        (Hydrate.whole_history_required_to_string reason)
        (Keeper_checkpoint_store.before_base_error_to_string error);
      Ok []
  in
  let missing =
    match
      Hydrate.missing_turns_after
        ~keepers_dir
        ~keeper_id
        ~first_message:(Keeper_turn_history.front_first_message history_front)
        ~tail_messages:messages
    with
    | Ok (Hydrate.Hydrated missing) -> Ok missing
    | Ok (Hydrate.Whole_history_required reason) -> of_the_whole reason
    | Error error -> Error error
  in
  match missing with
  | Ok missing -> From_turn (messages @ missing)
  | Error error ->
    warn_unread ~keeper_id error;
    From_turn messages
;;

let handoff_messages handoff =
  Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () -> Store.handoff_messages handoff)
;;

let load ~keepers_dir ~keeper_id ~prefer_handoff ~history_front ~initial messages =
  let handoff =
    if prefer_handoff
    then Store.load_handoff_context ~keepers_dir ~keeper_id |> Result.map handoff_messages
    else Ok []
  in
  match handoff with
  | Ok (_ :: _ as handoff) ->
    From_handoff
      { turns = List.filter goes_with_every_start messages @ handoff
      ; nudges = nudges_after ~initial messages
      }
  | Ok [] -> with_missing_turns ~keepers_dir ~keeper_id ~history_front messages
  | Error error ->
    warn_unread ~keeper_id error;
    From_turn messages
;;

let turn_start = Keeper_carried_front.Turn_boundary { end_atom = 0 }

let turn_of (atom : Atom.atom) =
  match atom.name with
  | Atom.In_turn { turn; ordinal = (_ : int) } -> Some (Ids.Turn_id.to_string turn)
  | Atom.Leading (_ : int) -> None
;;

(* The turns no message of which comes after [end_atom]. *)
let turns_read_by ~end_atom history =
  let read = Hashtbl.create 64 in
  Array.iteri
    (fun index atom ->
       match turn_of atom with
       | None -> ()
       | Some turn when index < end_atom -> Hashtbl.replace read turn ()
       | Some turn -> Hashtbl.remove read turn)
    (Atom.atoms_of_messages history);
  read
;;

let after_last_read ~read turns =
  let is_read atom = Option.fold ~none:false ~some:(Hashtbl.mem read) (turn_of atom) in
  Atom.atoms_of_messages turns
  |> Array.fold_left
       (fun (next, opens_at) atom -> next + 1, if is_read atom then next + 1 else opens_at)
       (0, 0)
  |> snd
;;

let read_end ~history { turns; nudges = _ } = function
  | Keeper_turn_driver_try_provider.No_read_end -> Keeper_turn_driver_try_provider.No_read_end
  | Keeper_turn_driver_try_provider.Covered { end_atom; working_state } ->
    let end_atom =
      Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
        after_last_read ~read:(turns_read_by ~end_atom history) turns)
    in
    Keeper_turn_driver_try_provider.Covered { end_atom; working_state }
;;

let window_observation (window : Runtime_model_input_tail_window.window_observation) =
  { window with model_input_front = Model_input_front.Stored.Handoff_list }
;;
