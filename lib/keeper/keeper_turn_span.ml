module Audit = Keeper_transition_audit

type outcome = Audit.completed_turn_outcome

type 'a t =
  { result : ('a, exn * Printexc.raw_backtrace) result
  ; outcome : outcome option
  }

let before_dispatch value = { result = Ok value; outcome = Some Audit.Turn_failed }

let interrupted ~continuation_committed exn backtrace =
  let outcome =
    if continuation_committed () then Audit.Turn_deferred
    else Audit.completed_turn_outcome_of_raised exn
  in
  { result = Error (exn, backtrace); outcome = Some outcome }

let observe ?(continuation_committed = fun () -> false) ~on_return invoke =
  let settled =
    match invoke () with
    | value -> { result = Ok value; outcome = on_return value }
    | exception exn ->
      (* Let the span close normally. Its generic exception handler cannot
         classify an Owner stop or a committed continuation. *)
      let backtrace = Printexc.get_raw_backtrace () in
      let captured = interrupted ~continuation_committed exn backtrace in
      (match captured.outcome with
       | Some Audit.Turn_failed ->
         Otel_spans.mark_error ~error_type:Agent_core.Error.(category_label Internal_category)
       | Some (Turn_deferred | Turn_cancelled | Turn_rested | Turn_substantive) | None -> ());
      captured
  in
  Option.iter (fun outcome ->
    Otel_spans.add_attrs
      ~attrs:[ "masc.turn.outcome", `String (Audit.completed_turn_outcome_to_string outcome) ] ())
    settled.outcome;
  settled

let finish ?(continuation_committed = fun () -> false) ~record run =
  let settled =
    match run () with
    | settled -> settled
    | exception exn ->
      interrupted ~continuation_committed exn (Printexc.get_raw_backtrace ())
  in
  match settled.result with
  | Ok value -> record settled.outcome; value
  | Error (exn, backtrace) ->
    (* A secondary cleanup failure cannot replace the initiating exception. *)
    (match record settled.outcome with
     | () -> ()
     | exception cleanup -> (* cancel-guard-ok: the original exception is resumed below. *)
       Keeper_context_core.log_keeper_exn ~label:"turn observation cleanup" cleanup);
    Printexc.raise_with_backtrace exn backtrace
