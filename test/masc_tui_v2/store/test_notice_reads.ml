(** RFC tui-rereads-what-the-notice-names: an observer notice re-reads only
    what it names. Each layer's checks are on the requests the store emits
    after the notice, by workspace. *)

open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_store

let t0 = Clock.Mono.of_ns 10_000_000_000L

let on_workspace ws =
  let m =
    Model.initial ~auth_session:Rbac.single_user_local_admin ~cols:140 ~rows:40
      ()
  in
  { m with nav = { m.nav with workspace = ws } }

let after_notice dataset (m : Model.t) =
  let _, cmds =
    Update.step ~now:t0 m
      (Msg.Sse_event
         {
           epoch = m.epoch;
           event =
             Msg.Sse_observer_delivery
               {
                 cursor = Some 1;
                 decoded =
                   Wire_observer.Event (Wire_observer.Dataset_changed dataset);
               };
         })
  in
  cmds

let reads_runtime_resolved cmds =
  List.exists
    (function
      | Cmd.Http_get { req = Cmd.Get_runtime_resolved; _ } -> true
      | _ -> false)
    (Cmd.flatten cmds)

(* Layer 1. Pulse used runtime/resolved for one number, the fallback drawn in
   the turns cell while turn counts are unknown. The shell's total_runtimes is
   the fallback left, so a provider notice on Pulse no longer re-reads the
   whole document (209 KB in the measured workspace). Keepers and Runtime
   keep their reads. *)
let test_a_provider_notice_on_pulse_does_not_read_runtime_resolved () =
  List.iter
    (fun dataset ->
      Alcotest.(check bool)
        "Pulse leaves runtime/resolved unread" false
        (reads_runtime_resolved (after_notice dataset (on_workspace Nav.Pulse)));
      Alcotest.(check bool)
        "Keepers still reads runtime/resolved" true
        (reads_runtime_resolved
           (after_notice dataset (on_workspace Nav.Keepers)));
      Alcotest.(check bool)
        "Runtime still reads runtime/resolved" true
        (reads_runtime_resolved
           (after_notice dataset (on_workspace Nav.Runtime))))
    [
      Wire_observer.Dataset_provider_standing;
      Wire_observer.Dataset_provider_usage;
    ]

let test_the_pulse_plan_does_not_read_runtime_resolved () =
  Alcotest.(check bool)
    "a forced Pulse plan leaves runtime/resolved unread" false
    (reads_runtime_resolved
       (View_fetches.fetches_for_current_view ~force:true
          (on_workspace Nav.Pulse)))

let () =
  Alcotest.run "notice_reads"
    [
      ( "layer 1: Pulse and runtime/resolved",
        [
          Alcotest.test_case
            "a provider notice on Pulse does not read runtime/resolved" `Quick
            test_a_provider_notice_on_pulse_does_not_read_runtime_resolved;
          Alcotest.test_case "the Pulse plan does not read runtime/resolved"
            `Quick test_the_pulse_plan_does_not_read_runtime_resolved;
        ] );
    ]
