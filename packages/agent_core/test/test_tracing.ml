(** [Tracing.with_span] and [Tracing.trace_context_headers]: a tracer that
    fails never changes the operation it observes. *)

open Alcotest
open Agent_core

let span : Tracing.span =
  { kind = Tool_exec; name = "observed"; agent_name = "tracing-test"; turn = 0 }
;;

(* A tracer that may raise before it enters the body, once the body has ended,
   or when it is asked for headers. *)
let tracer ?before ?after ?context () : Tracing.t =
  let fail = Option.iter raise in
  (module struct
    let with_span _span f =
      fail before;
      match f () with
      | result ->
        fail after;
        result
      | exception exn ->
        fail after;
        raise exn
    ;;

    let trace_context_headers () =
      fail context;
      [ "traceparent", "00-trace-span-01" ]
    ;;
  end)
;;

let headers = list (pair string string)

(* Runs [body] under [tracer] and returns what the caller saw and how many
   times the body ran. *)
let observe tracer body =
  let runs = ref 0 in
  let outcome =
    match
      Tracing.with_span tracer span (fun () ->
        incr runs;
        body ())
    with
    | value -> Ok value
    | exception exn -> Error exn
  in
  outcome, !runs
;;

let check_outcome label ~expected (outcome, runs) =
  (match expected, outcome with
   | Ok expected, Ok value -> check int (label ^ ": value") expected value
   | Error expected, Error exn ->
     check bool (label ^ ": the same exception") true (expected == exn)
   | Ok _, Error exn -> failf "%s: raised %s" label (Printexc.to_string exn)
   | Error _, Ok _ -> failf "%s: the exception was swallowed" label);
  runs
;;

let test_ordinary_failure_changes_nothing () =
  let broken = Failure "trace output closed" and body_error = Failure "body" in
  List.iter
    (fun (label, tracer) ->
       let once = check int (label ^ ": the body ran once") 1 in
       once (check_outcome label ~expected:(Ok 42) (observe tracer (fun () -> 42)));
       once
         (check_outcome
            label
            ~expected:(Error body_error)
            (observe tracer (fun () -> raise body_error))))
    [ "null", Tracing.null
    ; "healthy", tracer ()
    ; "fails at the start", tracer ~before:broken ()
    ; "fails at the end", tracer ~after:broken ()
    ]
;;

let first_location backtrace =
  match Printexc.backtrace_slots backtrace with
  | Some slots when Array.length slots > 0 -> Printexc.Slot.location slots.(0)
  | Some _ | None -> None
;;

let test_body_backtrace_survives () =
  let was_recording = Printexc.backtrace_status () in
  Printexc.record_backtrace true;
  Fun.protect ~finally:(fun () -> Printexc.record_backtrace was_recording)
  @@ fun () ->
  let raised_at = ref None in
  let body () =
    try failwith "body" with
    | exn ->
      let backtrace = Printexc.get_raw_backtrace () in
      raised_at := first_location backtrace;
      Printexc.raise_with_backtrace exn backtrace
  in
  match Tracing.with_span (tracer ~after:(Failure "trace output closed") ()) span body with
  | () -> fail "the body's exception was swallowed"
  | exception Failure _ ->
    let seen = first_location (Printexc.get_raw_backtrace ()) in
    check bool "the location is recorded" true (Option.is_some seen);
    check bool "the first location is the body's" true (seen = !raised_at)
;;

(* An interrupt or a cancellation that arrives inside the tracer is not the
   tracer's failure: it stops the operation, bare or wrapped by a cleanup. *)
let test_control_exceptions_propagate () =
  let backtrace = Printexc.get_callstack 0 in
  let cancelled = Eio.Cancel.Cancelled (Failure "cancelled test scope") in
  List.iter
    (fun (label, control) ->
       let expect ~runs what tracer body =
         let label = Printf.sprintf "%s %s" label what in
         check int (label ^ ": body runs") runs
           (check_outcome label ~expected:(Error control) (observe tracer body))
       in
       expect ~runs:0 "at the start" (tracer ~before:control ()) (fun () -> 42);
       expect ~runs:1 "at the end" (tracer ~after:control ()) (fun () -> 42);
       expect ~runs:1 "after a body failure" (tracer ~after:control ()) (fun () ->
         failwith "body");
       check_raises (label ^ " while reading headers") control (fun () ->
         ignore (Tracing.trace_context_headers (tracer ~context:control ()))))
    [ "interrupt", Sys.Break
    ; "cancellation", cancelled
    ; "wrapped interrupt", Fun.Finally_raised Sys.Break
    ; "wrapped cancellation", Fun.Finally_raised cancelled
    ; ( "cancellation beside another error"
      , Eio.Exn.Multiple [ Failure "other", backtrace; cancelled, backtrace ] )
    ]
;;

let test_trace_context_headers () =
  let read tracer = Tracing.trace_context_headers tracer in
  check headers "null has none" [] (read Tracing.null);
  check headers "a tracer's own" [ "traceparent", "00-trace-span-01" ] (read (tracer ()));
  check headers "none when the tracer fails" []
    (read (tracer ~context:(Sys_error "no context") ()))
;;

let () =
  run
    "Tracing"
    [ ( "with_span"
      , [ test_case "an ordinary tracer failure changes nothing" `Quick
            test_ordinary_failure_changes_nothing
        ; test_case "the body's backtrace survives" `Quick test_body_backtrace_survives
        ; test_case "control exceptions propagate" `Quick test_control_exceptions_propagate
        ] )
    ; "context", [ test_case "headers" `Quick test_trace_context_headers ]
    ]
;;
