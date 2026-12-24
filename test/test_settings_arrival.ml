module Arrival = Masc.Settings_arrival

let arrived = function
  | Ok (arrival : Arrival.t) -> arrival
  | Error reason -> Alcotest.fail reason
;;

let changes = Alcotest.testable (Fmt.any "changes") ( = )

let incoming =
  {|# Notes of the first server.
[transport]
port = 8935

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

let here = "[runtime]\ndefault = \"old\"\n\n[transport] # this machine\nport = 9000\n\n[discord]\nenabled = false\n"

let test_runtime () =
  let arrival = arrived (Arrival.runtime ~key_file:(fun (_ : string) -> None) ~here:(Some here) incoming) in
  Alcotest.(check string)
    "the port here stays, and the rest is what the file says"
    {|# Notes of the first server.
[transport] # this machine
port = 9000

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
  let scattered = "[transport]\nport = 1\n\n[voice]\ndefault = \"calm\"\n\n[transport.limits]\nstreams = 2\n" in
  Alcotest.(check string)
    "also where a table of the server is written in two places"
    scattered
    (arrived (Arrival.runtime ~key_file:(fun (_ : string) -> None) ~here:(Some scattered) scattered)).text;
  Alcotest.(check bool)
    "a table with no section of its own is refused, not guessed"
    true
    (Result.is_error (Arrival.runtime ~key_file:(fun (_ : string) -> None) ~here:(Some here) "transport.port = 1\n"))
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

let () =
  Alcotest.run
    "Settings_arrival"
    [ ( "arrival"
      , [ Alcotest.test_case "runtime.toml" `Quick test_runtime
        ; Alcotest.test_case "1Password" `Quick test_one_password
        ; Alcotest.test_case "group" `Quick test_group
        ] )
    ]
;;
