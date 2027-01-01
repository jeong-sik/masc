
(* The count a session's next prompt compares its first count with. A host
   that reports only [used] shows a compaction as a count lower than the one
   before (Antigravity, Vibe), so the next prompt needs the count the last one
   left. *)
type baseline =
  | No_count
  (* A session with no recorded or replayed occupancy. *)
  | Counted of int
  | Count_lost
(* A session kept across a Gate pause whose stopped prompt left no count. *)

let prior_context_used = function
  | Counted used -> Some used
  | No_count | Count_lost -> None
;;

type t =
  { mutable info : Runtime_acp_protocol.session_info
  ; mutable baseline : baseline
  ; mutable projected : Runtime_acp_compaction.t
  }

type binding =
  | Empty
  | Detached of { session_id : string; baseline : baseline }
  | Open of t

type slot = binding ref

let create () : slot = ref Empty

let current slot =
  match !slot with
  | Open session -> Some session
  | Empty | Detached _ -> None
;;

let close_current slot ~close =
  match !slot with
  | Empty | Detached _ -> ()
  | Open session ->
    let session_id = session.info.session_id in
    slot := Detached { session_id; baseline = session.baseline };
    close session_id
;;

let attach slot info baseline =
  let session = { info; baseline; projected = Runtime_acp_compaction.empty } in
  slot := Open session;
  session
;;

let start slot ~close ~open_session =
  close_current slot ~close;
  Result.map (fun info -> attach slot info No_count) (open_session ())
;;

let resume slot (info : Runtime_acp_protocol.session_info) =
  let baseline =
    match info.replayed_context_used with
    | Some n when n > 0 -> Counted n
    | None | Some _ ->
      (match !slot with
       | Detached { session_id; baseline } when String.equal session_id info.session_id ->
         baseline
       | Empty | Detached _ | Open _ -> No_count)
  in
  attach slot info baseline
;;

let info session = session.info
let baseline session = session.baseline

let refresh_required session observed =
  Runtime_acp_compaction.since ~unconfirmed:() ~previous:session.projected observed
  |> Runtime_context_laws.refresh_required
;;

let settled_projection session observed = session.projected <- observed

let observe_latest session latest =
  match session.baseline, latest with
  | Count_lost, _ | (No_count | Counted _), None -> ()
  | (No_count | Counted _), Some { Runtime_acp_connection.held_tokens; _ } ->
    session.baseline <- Counted held_tokens
;;

let reconfigure client session ~mode ~model ?effort () =
  Runtime_acp_session.reconfigure_session client session.info ~mode ~model ?effort ()
  |> Result.map (fun info -> session.info <- info)
;;

let observe_metadata ~driver session event =
  session.info <- Runtime_acp_session.session_after_event ~driver session.info event
;;

let completed session = function
  | Some used -> session.baseline <- Counted used
  | None -> ()
;;

let stopped session count =
  session.baseline <- (match count with Some used -> Counted used | None -> Count_lost)
;;

(* What a turn's settlement knows about the host compacting the session. *)
type compaction_reading =
  | Prompt_compaction of Runtime_acp_client.context_compaction
  | No_prompt_compaction
  (* The prompt's compaction never came back: the host stopped the turn before
     the prompt returned, or the prompt returned an error. *)
  | Session_count_lost
(* The prompt saw no fall, but it started without the count to compare its
   first count with. *)

let compaction_reading ~baseline_at_start = function
  | None -> No_prompt_compaction
  | Some Runtime_acp_client.No_compaction_observed ->
    (match baseline_at_start with
     | Count_lost -> Session_count_lost
     | No_count | Counted _ -> Prompt_compaction Runtime_acp_client.No_compaction_observed)
  | Some ((Runtime_acp_client.Compacted | Runtime_acp_client.Compaction_unknown _) as compaction) ->
    Prompt_compaction compaction
;;

(* Whether a turn's settlement clears held_context, so the next turn sends the
   whole World State again: the host compacted the session during the turn, or
   masc cannot rule it out. *)
let settlement_clears_held ~keeper_name ~session_id = function
  | Prompt_compaction reading ->
    (match reading with
     | No_compaction_observed | Compacted -> ()
     | Compaction_unknown unknown ->
       Log.Keeper.warn
         ~keeper_name
         "ACP session %s may have compacted; the next turn sends the whole World State \
          again: %s"
         session_id
         (Runtime_acp_client.compaction_unknown_to_string unknown));
    Runtime_context_laws.refresh_required reading
  | No_prompt_compaction ->
    Log.Keeper.warn
      ~keeper_name
      "ACP session %s: the stopped prompt returned no compaction (stopped first or \
       ended in an error), so it may have compacted; the next turn sends the whole \
       World State again"
      session_id;
    true
  | Session_count_lost ->
    Log.Keeper.warn
      ~keeper_name
      "ACP session %s was kept after a stopped prompt that left no count, so a \
       compaction at this prompt's start cannot be seen; the next turn sends the whole \
       World State again"
      session_id;
    true
;;
