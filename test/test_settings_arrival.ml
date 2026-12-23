module Arrival = Masc.Settings_arrival
module Mode = Masc.Keeper_activation_mode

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
    "the port here stays, the first server's connector does not come, the rest is untouched"
    {|# Notes of the first server.
[transport] # this machine
port = 9000

[providers.fixture] # the account
protocol = "openai-compatible-http"
notes = """
[transport]
"""

[voice]
default = "calm"
[discord]
enabled = false
|}
    arrival.text;
  Alcotest.check
    changes
    "the replaced tables are named"
    [ Arrival.Tables_of_this_server [ "discord"; "slack"; "transport" ] ]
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

let keeper mode =
  "[keeper]\ninstructions = \"Work.\"\n"
  ^ Option.fold
      ~none:""
      ~some:(fun mode -> Printf.sprintf "activation_mode = %S\n" (Mode.to_string mode))
      mode
;;

let test_keeper () =
  let autonomous = keeper (Some Mode.Autonomous) in
  let check label ~here ~registered expected =
    Alcotest.check
      changes
      label
      expected
      (arrived (Arrival.keeper ~here ~registered ~name:"alpha.toml" autonomous)).changes
  in
  check "a name never registered here waits for its start" ~here:None ~registered:false [];
  check
    "a name registered here would start at the next boot"
    ~here:None
    ~registered:true
    [ Arrival.Activation_mode (Some Mode.Manual) ];
  check
    "a Keeper that is here keeps its mode"
    ~here:(Some (Some Mode.On_demand))
    ~registered:true
    [ Arrival.Activation_mode (Some Mode.On_demand) ];
  check
    "and keeps having none"
    ~here:(Some None)
    ~registered:true
    [ Arrival.Activation_mode None ];
  Alcotest.(check string)
    "the rest of the declaration is untouched"
    (keeper None)
    (arrived (Arrival.keeper ~here:(Some None) ~registered:true ~name:"alpha.toml" autonomous)).text
;;

(* A patch file with no [enabled] is on. *)
let test_patch () =
  let line = "[patch]\nname = \"Line\"\ndescription = \"\"\n" in
  let enabled arrival =
    match Patchbay_toml.parse_stored ~id:"line" arrival.Arrival.text with
    | Ok patch -> patch.enabled
    | Error error -> Alcotest.fail (Patchbay_toml.parse_error_to_string error)
  in
  let fresh = arrived (Arrival.patch ~here:None ~id:"line" line) in
  Alcotest.(check bool) "a new patch is off" false (enabled fresh);
  Alcotest.check changes "and says so" [ Arrival.Patch_enabled false ] fresh.changes;
  let kept = arrived (Arrival.patch ~here:(Some true) ~id:"line" line) in
  Alcotest.(check bool) "one that is on here stays on" true (enabled kept)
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

let test_lane_addon () =
  let declaration = "# The clock.\nid = \"clock\"\nrun_id = \"world\"\n[binding]\nsources = []\n" in
  let check what ~here ~on ~changes:expected =
    let arrival = arrived (Arrival.lane_addon ~here declaration) in
    Alcotest.(check (result bool string))
      what
      (Ok on)
      (Masc.Lane_addon_config.source_enabled arrival.text);
    Alcotest.check changes what expected arrival.changes
  in
  check "a new one arrives off, also without the line" ~here:None ~on:false
    ~changes:[ Arrival.Addon_enabled false ];
  check "one that runs here keeps running" ~here:(Some true) ~on:true ~changes:[];
  check "one that is off here stays off" ~here:(Some false) ~on:false
    ~changes:[ Arrival.Addon_enabled false ]
;;

let () =
  Alcotest.run
    "Settings_arrival"
    [ ( "arrival"
      , [ Alcotest.test_case "runtime.toml" `Quick test_runtime
        ; Alcotest.test_case "Keeper" `Quick test_keeper
        ; Alcotest.test_case "patch" `Quick test_patch
        ; Alcotest.test_case "group" `Quick test_group
        ; Alcotest.test_case "Lane Add-on" `Quick test_lane_addon
        ] )
    ]
;;
