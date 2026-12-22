module Line = Keeper_slack_guest_inbox_line
module Conversation = Keeper_slack_guest_conversation
module Run_id = Line.Run_id

module Claim = struct
  type t =
    { event_id : Line.Event_id.t
    ; run_id : Run_id.t
    ; row : int  (** The [claimed] row's place among all rows, from 0. *)
    }

  let event_id claim = claim.event_id
  let run_id claim = claim.run_id

  let equal a b =
    Line.Event_id.equal a.event_id b.event_id && Run_id.equal a.run_id b.run_id && Int.equal a.row b.row
  ;;
end

type release =
  { released_by : Run_id.t
  ; received_before : int
  }

type state =
  | Received
  | Claimed of Claim.t
  | Released of release
  | Acting of Claim.t
  | Answering of Claim.t
  | Answered
  | Failed

let state_equal a b =
  match a, b with
  | Received, Received | Answered, Answered | Failed, Failed -> true
  | Released x, Released y ->
    Run_id.equal x.released_by y.released_by && Int.equal x.received_before y.received_before
  | Claimed x, Claimed y | Acting x, Acting y | Answering x, Answering y -> Claim.equal x y
  | ( (Received | Claimed _ | Released _ | Acting _ | Answering _ | Answered | Failed)
    , (Received | Claimed _ | Released _ | Acting _ | Answering _ | Answered | Failed) ) ->
    false
;;

let state_to_string = function
  | Received -> "received"
  | Claimed claim -> "claimed by run " ^ Run_id.to_string claim.Claim.run_id
  | Released release -> "released by run " ^ Run_id.to_string release.released_by
  | Acting claim -> "acting in run " ^ Run_id.to_string claim.Claim.run_id
  | Answering claim -> "answering in run " ^ Run_id.to_string claim.Claim.run_id
  | Answered -> "answered"
  | Failed -> "failed"
;;

type entry =
  { received : Line.received
  ; state : state
  ; order : int
  }

type illegal_transition =
  { event_id : Line.Event_id.t
  ; from : state option
  ; line : Line.kind
  }

let illegal_transition_to_string { event_id; from; line } =
  Printf.sprintf
    "event %s: a %s row cannot follow %s"
    (Line.Event_id.to_string event_id)
    (Line.kind_to_string line)
    (match from with
     | None -> "no received row"
     | Some state -> "the state " ^ state_to_string state)
;;

type apply_error =
  | Illegal of illegal_transition
  | Foreign_keeper of
      { event_id : Line.Event_id.t
      ; engine_name : string
      }

let apply_error_to_string = function
  | Illegal illegal -> illegal_transition_to_string illegal
  | Foreign_keeper { event_id; engine_name } ->
    Printf.sprintf
      "event %s: the conversation is Keeper %s's, not this inbox's"
      (Line.Event_id.to_string event_id)
      engine_name
;;

let compare_thread (a : Conversation.thread) (b : Conversation.thread) =
  match a, b with
  | Conversation.Thread x, Conversation.Thread y -> String.compare x y
  | Conversation.Direct_message, Conversation.Direct_message -> 0
  | Conversation.Thread _, Conversation.Direct_message -> -1
  | Conversation.Direct_message, Conversation.Thread _ -> 1
;;

module Key_map = Map.Make (struct
    type t = Conversation.key

    let compare (a : t) (b : t) =
      match String.compare a.engine_name b.engine_name with
      | 0 ->
        (match String.compare a.team_id b.team_id with
         | 0 ->
           (match String.compare a.channel_id b.channel_id with
            | 0 ->
              (match compare_thread a.thread b.thread with
               | 0 ->
                 (match Authz_types.Slack_team_id.compare a.sender.team b.sender.team with
                  | 0 ->
                    (match Authz_types.Slack_user_id.compare a.sender.user b.sender.user with
                     | 0 -> Option.compare Authz_types.Slack_guest_grant_id.compare a.grant_id b.grant_id
                     | order -> order)
                  | order -> order)
               | order -> order)
            | order -> order)
         | order -> order)
      | order -> order
    ;;
  end)

module Event_map = Map.Make (Line.Event_id)
module Run_set = Set.Make (Run_id)

type joined =
  { team_id : string
  ; channel_id : string
  ; root_ts : string
  ; grant_id : Authz_types.Slack_guest_grant_id.t
  }

module Joined_set = Set.Make (struct
    type t = joined

    let compare a b =
      match String.compare a.team_id b.team_id with
      | 0 ->
        (match String.compare a.channel_id b.channel_id with
         | 0 ->
           (match String.compare a.root_ts b.root_ts with
            | 0 -> Authz_types.Slack_guest_grant_id.compare a.grant_id b.grant_id
            | order -> order)
         | order -> order)
      | order -> order
    ;;
  end)

type t =
  { engine_name : string
  ; entries : entry Event_map.t
  ; unfinished : Line.Event_id.t list Key_map.t
        (* Per conversation, in received order; a key with none is absent. *)
  ; joined : Joined_set.t
  ; next_order : int  (* The [received] rows taken. *)
  ; rows : int  (* Every row taken: the next row's place. *)
  ; runs : Run_set.t  (* The runs [claimed] rows name. *)
  }

let empty ~engine_name =
  { engine_name
  ; entries = Event_map.empty
  ; unfinished = Key_map.empty
  ; joined = Joined_set.empty
  ; next_order = 0
  ; rows = 0
  ; runs = Run_set.empty
  }
;;

(* RFC §3.2 가져가기. A released message waits for the Keeper's next guest
   message or the next start: the run that gave it back takes it again only
   after a newer [received] row, so a runner that keeps asking does not
   claim and release the same message over and over. *)
let claimable_state t ~run_id = function
  | Received -> true
  | Released { released_by; received_before } ->
    (not (Run_id.equal released_by run_id)) || t.next_order > received_before
  | Claimed held -> not (Run_id.equal held.Claim.run_id run_id)
  | Acting _ | Answering _ | Answered | Failed -> false
;;

(* Every (state, row) pair is written out, so a new state or row kind does
   not compile until each of its pairs is decided here. The § and step
   numbers are RFC a-keeper-answers-its-slack-guests §3.2. [t] is the table
   before the row: its row count is the row's place. *)
let transition t from (line : Line.t) =
  match from, line with
  (* The gateway's first row for an event. *)
  | None, Line.Received _ -> Some Received
  (* Every other row is about a message the inbox received. *)
  | None, (Line.Claimed _ | Line.Released _ | Line.Acting _ | Line.Answering _ | Line.Answered _ | Line.Failed _) ->
    None
  (* A second [received]: the store answers Duplicate and writes nothing. *)
  | Some (Received | Claimed _ | Released _ | Acting _ | Answering _ | Answered | Failed), Line.Received _ ->
    None
  (* 가져가기: a received message, a released one the run may take again,
     or a claim of an earlier run, which ended with that run. *)
  | Some ((Received | Released _ | Claimed _) as state), Line.Claimed { event_id; run_id } ->
    if claimable_state t ~run_id state
    then Some (Claimed { Claim.event_id; run_id; row = t.rows })
    else None
  (* A message that acted is never taken again; one being answered or
     finished has nothing left to take. *)
  | Some (Acting _ | Answering _ | Answered | Failed), Line.Claimed _ -> None
  (* Steps 2 and 4, Account_busy and the exit before [answering]: a claim
     without [acting] goes back. *)
  | Some (Claimed claim), Line.Released _ ->
    Some (Released { released_by = claim.Claim.run_id; received_before = t.next_order })
  (* Only a claim is given back. After [acting] the executor writes
     [failed] instead (steps 4 and the exit rule). *)
  | Some (Received | Released _ | Acting _ | Answering _ | Answered | Failed), Line.Released _ -> None
  (* The walk is about to have its first tool effect. *)
  | Some (Claimed claim), Line.Acting _ -> Some (Acting claim)
  (* Only the first effect is written, and only by a running walk. *)
  | Some (Received | Released _ | Acting _ | Answering _ | Answered | Failed), Line.Acting _ -> None
  (* Step 5: the answer is about to be sent. *)
  | Some (Claimed claim | Acting claim), Line.Answering _ -> Some (Answering claim)
  | Some (Received | Released _ | Answering _ | Answered | Failed), Line.Answering _ -> None
  (* Step 8: the answer was sent. *)
  | Some (Answering _), Line.Answered _ -> Some Answered
  | Some (Received | Claimed _ | Released _ | Acting _ | Answered | Failed), Line.Answered _ -> None
  (* Steps 2 and 4, a failed walk or send, the exit rule, and the server
     start: a message being worked on is closed. *)
  | Some (Claimed _ | Acting _ | Answering _), Line.Failed _ -> Some Failed
  (* A message nobody holds is taken before it is closed; a finished one
     stays finished. *)
  | Some (Received | Released _ | Answered | Failed), Line.Failed _ -> None
;;

let finished = function
  | Answered | Failed -> true
  | Received | Claimed _ | Released _ | Acting _ | Answering _ -> false
;;

let granted_conversation (received : Line.received) =
  Conversation.for_grant received.conversation ~grant_id:received.grant_id

let add t (received : Line.received) state =
  let key = granted_conversation received in
  let entry = { received; state; order = t.next_order } in
  let waiting = Option.value (Key_map.find_opt key t.unfinished) ~default:[] in
  let join root_ts =
    Joined_set.add
      { team_id = key.team_id; channel_id = key.channel_id; root_ts; grant_id = received.grant_id }
      t.joined
  in
  let joined =
    match key.thread, received.dm_thread with
    | Conversation.Thread root_ts, _ -> join root_ts
    | Conversation.Direct_message, Some (Line.Messages_tab root) -> join (Line.Ts.to_string root)
    | Conversation.Direct_message, (None | Some (Line.Direct_reply _)) -> t.joined
  in
  { t with
    entries = Event_map.add received.event_id entry t.entries
  ; unfinished = Key_map.add key (waiting @ [ received.event_id ]) t.unfinished
  ; joined
  ; next_order = t.next_order + 1
  }
;;

let update t entry state =
  let entry = { entry with state } in
  let key = granted_conversation entry.received in
  let unfinished =
    if not (finished state)
    then t.unfinished
    else (
      match
        List.filter
          (fun id -> not (Line.Event_id.equal id entry.received.event_id))
          (Option.value (Key_map.find_opt key t.unfinished) ~default:[])
      with
      | [] -> Key_map.remove key t.unfinished
      | waiting -> Key_map.add key waiting t.unfinished)
  in
  { t with entries = Event_map.add entry.received.event_id entry t.entries; unfinished }
;;

(* The row is in: count it, and remember the run a [claimed] row names. *)
let taken t (line : Line.t) =
  let runs =
    match line with
    | Line.Claimed { run_id; event_id = _ } -> Run_set.add run_id t.runs
    | Line.Received _ | Line.Released _ | Line.Acting _ | Line.Answering _ | Line.Answered _
    | Line.Failed _ -> t.runs
  in
  { t with rows = t.rows + 1; runs }
;;

let apply t line =
  let event_id = Line.event_id line in
  let current = Event_map.find_opt event_id t.entries in
  let from = Option.map (fun entry -> entry.state) current in
  let illegal = Error (Illegal { event_id; from; line = Line.kind line }) in
  match transition t from line, current, line with
  | None, (Some _ | None), (_ : Line.t) -> illegal
  | Some state, None, Line.Received received ->
    if String.equal received.conversation.engine_name t.engine_name
    then Ok (taken (add t received state) line)
    else Error (Foreign_keeper { event_id; engine_name = received.conversation.engine_name })
  | Some state, Some entry, (_ : Line.t) -> Ok (taken (update t entry state) line)
  (* The matrix takes no row but [received] for an unknown event. *)
  | ( Some _
    , None
    , ( Line.Claimed _ | Line.Released _ | Line.Acting _ | Line.Answering _ | Line.Answered _
      | Line.Failed _ ) ) ->
    illegal
;;

let find t event_id = Event_map.find_opt event_id t.entries

type stale_claim =
  { claim : Claim.t
  ; current : state option
  }

let stale_claim_to_string { claim; current } =
  Printf.sprintf
    "event %s: the claim of run %s does not hold it; %s"
    (Line.Event_id.to_string claim.Claim.event_id)
    (Run_id.to_string claim.Claim.run_id)
    (match current with
     | None -> "the inbox has no such event"
     | Some state -> "its state is " ^ state_to_string state)
;;

let holding t claim =
  let current = find t claim.Claim.event_id in
  let stale = Error { claim; current = Option.map (fun entry -> entry.state) current } in
  match current with
  | None -> stale
  | Some entry ->
    (match entry.state with
     | Claimed held | Acting held | Answering held ->
       if Claim.equal held claim then Ok entry else stale
     | Received | Released _ | Answered | Failed -> stale)
;;

let claimable t ~run_id entry = claimable_state t ~run_id entry.state

let heads t =
  Key_map.fold
    (fun _ waiting heads ->
       match waiting with
       | [] -> heads
       | first :: (_ : Line.Event_id.t list) ->
         (match find t first with
          | Some entry -> entry :: heads
          | None -> heads))
    t.unfinished
    []
;;

let next_claim t ~run_id =
  List.fold_left
    (fun best entry ->
       if not (claimable t ~run_id entry)
       then best
       else (
         match best with
         | Some oldest when oldest.order < entry.order -> best
         | Some _ | None -> Some entry))
    None
    (heads t)
;;

type claim_taken =
  { line : Line.t
  ; table : t
  ; claim : Claim.t
  ; received : Line.received
  }

(* [next_claim] gave a message [run_id] may take: the test the matrix makes
   for a [claimed] row, so the row is taken without asking it again. *)
let take_next t ~run_id =
  Option.map
    (fun (entry : entry) ->
       let event_id = entry.received.event_id in
       let claim = { Claim.event_id; run_id; row = t.rows } in
       let line = Line.Claimed { event_id; run_id } in
       { line; table = taken (update t entry (Claimed claim)) line; claim; received = entry.received })
    (next_claim t ~run_id)
;;

type restart =
  { rerunnable : entry list
  ; notify : entry list
  ; close_silently : entry list
  }

type restart_refusal = Run_seen of Run_id.t

let restart_refusal_to_string (Run_seen run_id) =
  Printf.sprintf "run %s already claimed in this inbox; a start needs a new run id" (Run_id.to_string run_id)
;;

type on_restart =
  | Rerun
  | Notify
  | Close_silently
  | Leave

(* RFC §3.2 「서버가 켜지면」. The run is new, so every claim, [acting] and
   [answering] belongs to a run that ended. [answering] wins over [acting]:
   the answer may have reached the guest, and a notice after it would
   contradict it. *)
let on_restart entry =
  match entry.state with
  | Answering _ -> Close_silently
  | Acting _ -> Notify
  | Received | Released _ | Claimed _ -> Rerun
  | Answered | Failed -> Leave
;;

let entries t =
  Event_map.bindings t.entries
  |> List.map snd
  |> List.sort (fun a b -> Int.compare a.order b.order)
;;

let restart t ~run_id =
  if Run_set.mem run_id t.runs
  then Error (Run_seen run_id)
  else (
    let rerunnable, notify, close_silently =
      List.fold_right
        (fun entry (rerunnable, notify, close_silently) ->
           match on_restart entry with
           | Rerun -> entry :: rerunnable, notify, close_silently
           | Notify -> rerunnable, entry :: notify, close_silently
           | Close_silently -> rerunnable, notify, entry :: close_silently
           | Leave -> rerunnable, notify, close_silently)
        (entries t)
        ([], [], [])
    in
    Ok { rerunnable; notify; close_silently })
;;

let joined_thread t ~grant_id ~team_id ~channel_id ~root_ts =
  Joined_set.mem { team_id; channel_id; root_ts; grant_id } t.joined
;;

let received_json (received : Line.received) =
  Keeper_slack_guest_inbox_wire.to_yojson (Line.Received received)
;;

let entry_equal a b =
  Int.equal a.order b.order
  && state_equal a.state b.state
  && Yojson.Safe.equal (received_json a.received) (received_json b.received)
;;

let equal a b =
  String.equal a.engine_name b.engine_name
  && Int.equal a.next_order b.next_order
  && Int.equal a.rows b.rows
  && Run_set.equal a.runs b.runs
  && Event_map.equal entry_equal a.entries b.entries
  && Key_map.equal (List.equal Line.Event_id.equal) a.unfinished b.unfinished
  && Joined_set.equal a.joined b.joined
;;
