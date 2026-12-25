open Alcotest

module Progress = Masc.Progress

let about = Some Masc.Sse.About.Workspace

(* What [run] sent, oldest first. *)
let sent run =
  let notifications = ref [] in
  Progress.set_sse_callback (fun ~about:(_ : Masc.Sse.About.t) json ->
    notifications := json :: !notifications);
  run ();
  List.rev !notifications

let param name json = Yojson.Safe.Util.(json |> member "params" |> member name)
let progress_of json = Yojson.Safe.Util.to_float (param "progress" json)

let test_a_notification_names_its_task () =
  match
    sent (fun () ->
      Progress.notify ~task_id:"test-task" ~about ~progress:0.75 ~message:"Processing..." ())
  with
  | [ json ] ->
    let open Yojson.Safe.Util in
    check string "jsonrpc version" "2.0" (json |> member "jsonrpc" |> to_string);
    check string "method" "notifications/progress" (json |> member "method" |> to_string);
    check string "task" "test-task" (param "taskId" json |> to_string);
    check (float 0.0) "progress" 0.75 (progress_of json);
    check string "message" "Processing..." (param "message" json |> to_string)
  | notifications -> failf "%d notifications were sent" (List.length notifications)

(* A producer that could not name its task's topic sends nothing (RFC
   keeper-events-reach-their-readers D1). *)
let test_a_task_without_a_topic_sends_nothing () =
  check int "nothing was sent" 0
    (List.length
       (sent (fun () -> Progress.notify ~task_id:"unnamed-task" ~about:None ~progress:0.5 ())))

let test_a_tracker_reports_each_step_and_the_end () =
  let notifications =
    sent (fun () ->
      let tracker = Progress.Tracker.create ~task_id:"steps" ~about ~total_steps:4 in
      Progress.Tracker.step tracker ();
      Progress.Tracker.step tracker ();
      Progress.Tracker.complete tracker ())
  in
  check (list (float 0.0)) "how far it came" [ 0.25; 0.5; 1.0 ]
    (List.map progress_of notifications)

let () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  run "progress"
    [ ( "notify"
      , [ test_case "a notification names its task" `Quick test_a_notification_names_its_task
        ; test_case "a task without a topic sends nothing" `Quick
            test_a_task_without_a_topic_sends_nothing
        ] )
    ; ( "tracker"
      , [ test_case "each step and the end are reported" `Quick
            test_a_tracker_reports_each_step_and_the_end
        ] )
    ]
