type turn_end =
  | Closed of Keeper_turn_log.outcome
  | Open
  | Not_in_log

type tool_count =
  { tool : string
  ; calls : int
  ; repeated : int
  ; failed : int
  }

type turn =
  { turn_ref : Ids.Turn_ref.t
  ; opened_at : float option
  ; first_call_at : float
  ; last_call_at : float
  ; ended : turn_end
  ; tools : tool_count list
  }

type failed_calls =
  { failure_class : Keeper_tool_call_view.failure_class option
  ; calls : int
  }

type attention =
  | Ended_not_completed of
      { turn_ref : Ids.Turn_ref.t
      ; outcome : Keeper_turn_log.outcome
      ; calls : int
      }
  | Failed_calls of failed_calls
  | Repeated_calls of
      { calls : int
      ; turns : int
      }

type t =
  { keeper : string
  ; from_ : float
  ; until : float
  ; calls : int
  ; calls_outside_turns : int
  ; turns : turn list
  ; attention : attention list
  ; truncated : bool
  ; ledger_from : float option
  ; counted_from : float
  }

module String_map = Map.Make (String)

(* A turn reference's text is its identity: [Ids.Turn_ref.of_string] reads it
   back. It keys maps here and is never read for meaning. *)
let key = Ids.Turn_ref.to_string

module Sent = Set.Make (struct
    type t = string * string

    let compare (tool_a, digest_a) (tool_b, digest_b) =
      match String.compare tool_a tool_b with
      | 0 -> String.compare digest_a digest_b
      | order -> order
    ;;
  end)

let sent rows =
  List.fold_left
    (fun sent (row : Keeper_tool_call_view.row) ->
      match row.input_fingerprint with
      | Some digest -> Sent.add (row.tool, digest) sent
      | None -> sent)
    Sent.empty
    rows
;;

(* The rows of each turn, oldest first, in the order of each turn's first row. *)
let by_turn rows =
  let _, groups =
    List.fold_left
      (fun (next, groups) (row : Keeper_tool_call_view.row) ->
        match row.turn_ref with
        | None -> next, groups
        | Some turn_ref ->
          (match String_map.find_opt (key turn_ref) groups with
           | Some (first, turn_ref, rows_rev) ->
             next, String_map.add (key turn_ref) (first, turn_ref, row :: rows_rev) groups
           | None -> next + 1, String_map.add (key turn_ref) (next, turn_ref, [ row ]) groups))
      (0, String_map.empty)
      rows
  in
  String_map.bindings groups
  |> List.map snd
  |> List.sort (fun (a, _, _) (b, _, _) -> Int.compare a b)
  |> List.map (fun ((_ : int), turn_ref, rows_rev) -> turn_ref, List.rev rows_rev)
;;

(* The turn a turn is compared with: of the turns of the same trace that
   made calls, the one with the nearest lower number, with every row it has
   in the window or before it. A turn that made no call in between does not
   break a loop: the connector timeline folds turns the same way. Turn
   numbers only grow within a trace, so this does not depend on where the
   rows sit: the ledger stamps a call when it ends, and two turns' rows can
   interleave. A trace's first turn that called has none. *)
let previous_rows ~turns turn_ref =
  let trace = Ids.Turn_ref.trace_id turn_ref in
  let number = Ids.Turn_ref.absolute_turn turn_ref in
  List.fold_left
    (fun best (other, rows) ->
      let other_number = Ids.Turn_ref.absolute_turn other in
      if String.equal (Ids.Turn_ref.trace_id other) trace && other_number < number
      then (
        match best with
        | Some (kept, (_ : Keeper_tool_call_view.row list))
          when Ids.Turn_ref.absolute_turn kept >= other_number -> best
        | Some _ | None -> Some (other, rows))
      else best)
    None
    turns
  |> Option.fold ~none:[] ~some:snd
;;

let failed (row : Keeper_tool_call_view.row) =
  match row.outcome with
  | Keeper_tool_call_view.Failed -> true
  | Keeper_tool_call_view.Succeeded | Deferred | Unsettled | Malformed -> false
;;

let tool_counts ~previous rows =
  let previous = sent previous in
  List.fold_left
    (fun counts (row : Keeper_tool_call_view.row) ->
      let repeated =
        match row.input_fingerprint with
        | Some digest -> Sent.mem (row.tool, digest) previous
        | None -> false
      in
      let count =
        match String_map.find_opt row.tool counts with
        | Some count -> count
        | None -> { tool = row.tool; calls = 0; repeated = 0; failed = 0 }
      in
      String_map.add
        row.tool
        { count with
          calls = count.calls + 1
        ; repeated = (count.repeated + if repeated then 1 else 0)
        ; failed = (count.failed + if failed row then 1 else 0)
        }
        counts)
    String_map.empty
    rows
  |> String_map.bindings
  |> List.map snd
  |> List.stable_sort (fun (a : tool_count) (b : tool_count) -> Int.compare b.calls a.calls)
;;

let in_log logged turn_ref =
  match String_map.find_opt (key turn_ref) logged with
  | None -> None, Not_in_log
  | Some { Keeper_activity_turns.opened_at; closed = Some outcome } -> Some opened_at, Closed outcome
  | Some { Keeper_activity_turns.opened_at; closed = None } -> Some opened_at, Open
;;

let ends_completed = function
  | Keeper_turn_log.Completed | Keeper_turn_log.Rolled_over -> true
  | Keeper_turn_log.Errored
  | Keeper_turn_log.Cancelled
  | Keeper_turn_log.Save_failed
  | Keeper_turn_log.Stale_save
  | Keeper_turn_log.Close_missing
  | Keeper_turn_log.Process_exited -> false
;;

let same_class (a : Keeper_tool_call_view.failure_class) (b : Keeper_tool_call_view.failure_class) =
  match a, b with
  | Dependency_unavailable, Dependency_unavailable
  | Policy_rejection, Policy_rejection
  | Runtime_failure, Runtime_failure
  | Workflow_rejection, Workflow_rejection
  | Operator_cancelled, Operator_cancelled -> true
  | ( ( Dependency_unavailable
      | Policy_rejection
      | Runtime_failure
      | Workflow_rejection
      | Operator_cancelled )
    , _ ) -> false
;;

let failed_by_class rows =
  let failed_rows = List.filter failed rows in
  None :: List.map Option.some Keeper_tool_call_view.all_of_failure_class
  |> List.filter_map (fun failure_class ->
    match
      List.length
        (List.filter
           (fun (row : Keeper_tool_call_view.row) ->
             Option.equal same_class row.failure_class failure_class)
           failed_rows)
    with
    | 0 -> None
    | calls -> Some (Failed_calls { failure_class; calls }))
;;

let calls_of_turn turn = List.fold_left (fun sum (count : tool_count) -> sum + count.calls) 0 turn.tools

let attention_calls = function
  | Ended_not_completed { calls; _ } | Failed_calls { calls; _ } | Repeated_calls { calls; _ } ->
    calls
;;

let attention turns rows =
  let ended_short =
    List.filter_map
      (fun turn ->
        match turn.ended with
        | Closed outcome when not (ends_completed outcome) ->
          Some (Ended_not_completed { turn_ref = turn.turn_ref; outcome; calls = calls_of_turn turn })
        | Closed _ | Open | Not_in_log -> None)
      turns
  in
  let repeated_of turn =
    List.fold_left (fun sum (count : tool_count) -> sum + count.repeated) 0 turn.tools
  in
  let repeated =
    match List.filter (fun turn -> repeated_of turn > 0) turns with
    | [] -> []
    | repeating ->
      [ Repeated_calls
          { calls = List.fold_left (fun sum turn -> sum + repeated_of turn) 0 repeating
          ; turns = List.length repeating
          }
      ]
  in
  ended_short @ failed_by_class rows @ repeated
  |> List.stable_sort (fun a b -> Int.compare (attention_calls b) (attention_calls a))
;;

let is_call (row : Keeper_tool_call_view.row) =
  match row.record_kind with
  | Keeper_tool_call_log.Tool_call -> true
  | Keeper_tool_call_log.Composition_run | Keeper_tool_call_log.Lifecycle_event -> false
;;

let calls rows = List.filter is_call rows

(* Where the counting starts. A cut window counted from its oldest row read;
   otherwise nothing before the ledger's oldest row could be counted. Never
   past [until], so [[counted_from, until)] stays a period. *)
let counted_from ~from_ ~until (window : Keeper_tool_call_view.window) =
  match window.truncated, window.entries, window.ledger_from with
  | true, (oldest : Keeper_tool_call_view.row) :: _, _ -> Float.max from_ oldest.ts
  | (true, [], Some start | false, _, Some start) when start > from_ -> Float.min start until
  | true, [], _ | false, _, _ -> from_
;;

let count ~keeper ~from_ ~until ~(window : Keeper_tool_call_view.window) ~before ~logged =
  let calls = calls window.entries in
  let before = List.filter is_call before in
  let grouped = by_turn calls in
  let every_turn = by_turn (calls @ before) in
  let logged =
    List.fold_left
      (fun logged (turn_ref, entry) -> String_map.add (key turn_ref) entry logged)
      String_map.empty
      logged
  in
  let turns =
    List.map
      (fun (turn_ref, rows) ->
        let opened_at, ended = in_log logged turn_ref in
        let first_call_at, last_call_at =
          List.fold_left
            (fun (first, last) (row : Keeper_tool_call_view.row) ->
              Float.min first row.ts, Float.max last row.ts)
            (Float.infinity, Float.neg_infinity)
            rows
        in
        { turn_ref
        ; opened_at
        ; first_call_at
        ; last_call_at
        ; ended
        ; tools = tool_counts ~previous:(previous_rows ~turns:every_turn turn_ref) rows
        })
      grouped
  in
  { keeper
  ; from_
  ; until
  ; calls = List.length calls
  ; calls_outside_turns =
      List.length
        (List.filter (fun (row : Keeper_tool_call_view.row) -> Option.is_none row.turn_ref) calls)
  ; turns
  ; attention = attention turns calls
  ; truncated = window.truncated
  ; ledger_from = window.ledger_from
  ; counted_from = counted_from ~from_ ~until window
  }
;;

let ( let* ) = Result.bind

let assemble ~keeper ~from_ ~until ~(window : Keeper_tool_call_view.window) ~read_before ~read_log =
  let count ~before ~logged = count ~keeper ~from_ ~until ~window ~before ~logged in
  match calls window.entries with
  | [] -> Ok (count ~before:[] ~logged:[])
  | (oldest : Keeper_tool_call_view.row) :: (_ : Keeper_tool_call_view.row list) as calls ->
    let* before = read_before ~until:oldest.ts in
    let turns = List.filter_map (fun (row : Keeper_tool_call_view.row) -> row.turn_ref) calls in
    let* logged = read_log ~since:oldest.ts ~turns in
    Ok (count ~before ~logged)
;;
