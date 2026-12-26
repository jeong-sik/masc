module Arrival = Masc.Settings_arrival

let arrived = function
  | Ok (arrival : Arrival.t) -> arrival
  | Error reason -> Alcotest.fail reason
;;

let changes = Alcotest.testable (Fmt.any "changes") ( = )

let incoming =
  {|# Notes of the first server.
[transport]
https_port = 8935

[providers.fixture] # the account
protocol = "openai-compatible-http"
notes = """
[transport]
"""

[slack.apps.lab]
enabled = true

[voice]
default = "calm"
|}
;;

let here = "[runtime]\ndefault = \"old\"\n\n[transport] # this machine\nhttps_port = 9000\n\n[discord]\nenabled = false\n"

let test_runtime () =
  let arrival = arrived (Arrival.runtime ~key_file:(fun (_ : string) -> None) ~here:(Some here) incoming) in
  Alcotest.(check string)
    "the port here stays, and the rest is what the file says"
    {|# Notes of the first server.
[transport] # this machine
https_port = 9000

[providers.fixture] # the account
protocol = "openai-compatible-http"
notes = """
[transport]
"""

[slack.apps.lab]
enabled = true

[voice]
default = "calm"
|}
    arrival.text;
  Alcotest.check
    changes
    "the replaced table is named"
    [ Arrival.Tables_of_this_server [ "transport" ] ]
    arrival.changes;
  Alcotest.check
    changes
    "the same file again changes nothing"
    []
    (arrived (Arrival.runtime ~key_file:(fun (_ : string) -> None) ~here:(Some arrival.text) arrival.text)).changes;
  Alcotest.(check string)
    "a file both servers have stays as it is"
    incoming
    (arrived (Arrival.runtime ~key_file:(fun (_ : string) -> None) ~here:(Some incoming) incoming)).text;
  let scattered = "[transport]\nhttps_port = 1\n\n[voice]\ndefault = \"calm\"\n\n[transport.limits]\nstreams = 2\n" in
  Alcotest.(check string)
    "also where a table of the server is written in two places"
    scattered
    (arrived (Arrival.runtime ~key_file:(fun (_ : string) -> None) ~here:(Some scattered) scattered)).text;
  Alcotest.(check bool)
    "a table with no section of its own is refused, not guessed"
    true
    (Result.is_error (Arrival.runtime ~key_file:(fun (_ : string) -> None) ~here:(Some here) "transport.https_port = 1\n"))
;;

let test_settings_of_another_release () =
  let arrive incoming = Arrival.runtime ~key_file:(fun (_ : string) -> None) ~here:(Some "") incoming in
  let arrival =
    arrived
      (arrive
         {|operator.gone_too = 1

[bootstrap]
# What a part that is gone waited.
gone_sec = 0.25
listener_retry_interval_sec = 0.25
startup_stall_sec = 240.0 # kept

[dashboard]
"gone list" = [
  "a", # one
]

[voice]
default = "calm"
|})
  in
  Alcotest.(check string)
    "only the settings this release does not have are taken out"
    {|
[bootstrap]
# What a part that is gone waited.
startup_stall_sec = 240.0 # kept

[dashboard]

[voice]
default = "calm"
|}
    arrival.text;
  Alcotest.check
    changes
    "and they are named"
    [ Arrival.Settings_left_out
        [ "operator.gone_too"
        ; "bootstrap.gone_sec"
        ; "bootstrap.listener_retry_interval_sec"
        ; "dashboard.\"gone list\""
        ]
    ]
    arrival.changes;
  let wrong = "[bootstrap]\nstartup_stall_sec = \"soon\"\n" in
  let kept = arrived (arrive wrong) in
  Alcotest.(check string) "a wrong value is left for the check of the save" wrong kept.text;
  Alcotest.check changes "and is not named as taken out" [] kept.changes;
  Alcotest.(check (result reject string))
    "what no line edit can take out is refused"
    (Error
       "this server does not know bootstrap.gone, and the file cannot be written without it: \
        the TOML edit cannot reach the requested key")
    (Result.map (fun (_ : Arrival.t) -> ()) (arrive "[[bootstrap.gone]]\nsec = 1\n"))
;;

(* The file as it ships, comments and arrays included, with one setting more in
   every table whose names are checked. *)
let test_every_table_of_the_shipped_file () =
  let shipped =
    In_channel.with_open_bin
      (Masc_test_deps.source_path "config/runtime.toml")
      In_channel.input_all
  in
  let table_of line =
    List.find_opt
      (fun table -> String.equal line ("[" ^ table ^ "]"))
      Keeper_runtime_config.owned_namespaces
  in
  let lines = String.split_on_char '\n' shipped in
  let older =
    List.concat_map
      (fun line ->
        match table_of line with
        | Some (_ : string) -> [ line; "gone_here = 1" ]
        | None -> [ line ])
      lines
    |> String.concat "\n"
  in
  let arrival =
    arrived (Arrival.runtime ~key_file:(fun (_ : string) -> None) ~here:(Some shipped) older)
  in
  Alcotest.(check string) "the rest is untouched" shipped arrival.text;
  (* These two are this server's whatever the file says, so nothing in them is
     taken out one by one. *)
  let whole = [ "one_password"; "transport" ] in
  let one_by_one =
    List.filter_map table_of lines
    |> List.filter (fun table -> not (List.mem table whole))
    |> List.sort String.compare
  in
  Alcotest.(check bool) "the shipped file has such tables" true (List.length one_by_one > 1);
  match arrival.changes with
  | [ Arrival.Tables_of_this_server tables; Arrival.Settings_left_out settings ] ->
    Alcotest.(check (list string)) "the tables of this server are named" whole tables;
    Alcotest.(check (list string))
      "and so is every setting that was taken out"
      (List.map (fun table -> table ^ ".gone_here") one_by_one)
      (List.sort String.compare settings)
  | _ -> Alcotest.fail "expected the tables that stay and the settings that were taken out"
;;

let one_password op = Printf.sprintf "[one_password]\nop = %S\n" op

let test_one_password () =
  let arrive ~here incoming =
    arrived (Arrival.runtime ~key_file:(fun (_ : string) -> None) ~here:(Some here) incoming)
  in
  let voice = "[voice]\ndefault = \"calm\"\n" in
  let kept = arrive ~here:(one_password "/here/op") (one_password "/there/op" ^ voice) in
  Alcotest.(check string)
    "the paths of this machine stay"
    (one_password "/here/op" ^ voice)
    kept.text;
  Alcotest.check
    changes
    "and the table is named"
    [ Arrival.Tables_of_this_server [ "one_password" ] ]
    kept.changes;
  Alcotest.(check string)
    "a server without 1Password does not get the paths of another"
    voice
    (arrive ~here:"" (one_password "/there/op" ^ voice)).text
;;

let test_group () =
  let id =
    match Patchbay_first_class.validate_slug "lab" with
    | Ok id -> id
    | Error reason -> Alcotest.fail reason
  in
  let arrival =
    arrived
      (Arrival.group
         ~known_goal:(String.equal "goal-here")
         ~id
         "[group]\nname = \"Lab\"\ngoals = [\"goal-here\", \"goal-there\"]\n")
  in
  Alcotest.check changes "the missing Goal is named" [ Arrival.Goals_dropped [ "goal-there" ] ] arrival.changes;
  match Keeper_group_config.parse_toml ~id arrival.text with
  | Ok group -> Alcotest.(check (list string)) "the Goal that is here stays" [ "goal-here" ] group.goals
  | Error error -> Alcotest.fail (Keeper_group_config.read_error_to_string error)
;;

let test_incoming_schedule_zone () =
  let open Schedule_domain in
  let id = "morning" in
  let actor = { id = "planner"; kind = Human_operator; display_name = None } in
  let payload = `Assoc ["kind", `String "consumer.note"; "body", `Assoc ["text", `String "update"]] in
  let daily timezone = Daily { hour = 9; minute = 0; second = 0; timezone } in
  let get = function Ok value -> value | Error detail -> Alcotest.fail detail in
  let request =
    create_request ~schedule_id:id ~requested_by:actor ~scheduled_by:actor ~requested_at:100.
      ~due_at:200. ~payload ~source:Operator_request ~recurrence:(daily "UTC") () |> get
  in
  let there = { request with recurrence = daily "Missing/Zone" } in
  let received = Arrival.schedule_of_text ~id (Arrival.schedule_text there) |> get in
  let plan = Arrival.schedule ~now:150. in
  Alcotest.(check bool) "new arrival has to run here" true
    (Result.is_error (plan ~here:None received));
  Alcotest.(check bool) "an unchanged record needs no new local time" true
    (Result.is_ok (plan ~here:(Some there) received));
  let ready = arrived (plan ~here:None request) in
  let planned = Arrival.schedule_of_text ~id ready.text |> get in
  Alcotest.(check (float 0.)) "the first instant survives the plan" request.due_at planned.due_at
;;

let () =
  Alcotest.run
    "Settings_arrival"
    [ ( "arrival"
      , [ Alcotest.test_case "runtime.toml" `Quick test_runtime
        ; Alcotest.test_case "an imported schedule must have a usable zone" `Quick test_incoming_schedule_zone
        ; Alcotest.test_case
            "settings of another release"
            `Quick
            test_settings_of_another_release
        ; Alcotest.test_case
            "every table of the shipped file"
            `Quick
            test_every_table_of_the_shipped_file
        ; Alcotest.test_case "1Password" `Quick test_one_password
        ; Alcotest.test_case "group" `Quick test_group
        ] )
    ]
;;
