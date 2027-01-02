(* One set of tools for every shared machine: what a call for a machine turns
   into, and what one caller is offered. No worker runs here. *)
open Alcotest
module T = Masc.Machine_tools
module Lane = Masc.Machine_lane
module Export = Masc.Lane_addon_tool_export
module Unready = Masc.Lane_addon_unready
module Types = Masc.Lane_addon_types
module C = Machine_controller_contract
module U = Yojson.Safe.Util

let machine_name = Lane.to_wire
let on machine fields = `Assoc (("machine", `String (machine_name machine)) :: fields)
let keys names = "keys", `List (List.map (fun name -> `String name) names)
let schema name = (Tool_definition_embedded.schema name).Masc_domain.input_schema

let pairs =
  List.concat_map (fun tool -> List.map (fun machine -> tool, machine) Lane.all) T.all

let label tool machine = Printf.sprintf "%s on %s" (T.name tool) (machine_name machine)

(* ---------- what is offered against what the workers take ---------- *)

let sample property =
  match U.member "enum" property, U.member "type" property with
  | `List (first :: _), _ -> first
  | _, `String "string" -> `String "ab"
  | _, `String "boolean" -> `Bool true
  | _, `String "array" -> `List [ `String "a" ]
  | _, `String "integer" ->
    (match U.member "minimum" property with `Int least -> `Int least | _ -> `Int 1)
  | _, other -> failf "no sample for a property of type %s" (Yojson.Safe.to_string other)

let offered tool =
  List.remove_assoc "machine" (U.to_assoc (U.member "properties" (schema (T.name tool))))

(* The fewest arguments a call can have, with [beside] among them. *)
let arguments ?beside tool =
  let required = List.map U.to_string (U.to_list (U.member "required" (schema (T.name tool)))) in
  let needed (name, _) = List.mem name required || Some name = beside in
  let fields =
    List.map (fun (name, property) -> name, sample property) (List.filter needed (offered tool)) in
  match tool, beside with
  | T.Press, (None | Some ("hold_frames" | "frames" | "sequence" | "include_frame")) ->
    keys [ "a" ] :: fields
  | _, (None | Some _) -> fields

(* The worker checks its own arguments against the schema it declares. *)
let worker_takes ({ worker; arguments } : T.call) =
  let name = T.worker_name worker in
  Result.is_ok
    (Tool_input_contract.check_arguments ~contract:Tool_input_contract.Declared_schema
       ~schema:(schema name) ~name ~args:arguments)

let reaches tool machine fields =
  match T.call tool (on machine fields) with
  | Error _ -> false
  | Ok call ->
    check bool (label tool machine ^ " stays on its machine") true
      (List.mem call.worker (T.workers tool machine));
    check bool (label tool machine ^ " is a call its worker takes") true (worker_takes call);
    true

let test_a_tool_reaches_every_machine_that_has_it () =
  List.iter
    (fun (tool, machine) ->
      check bool (label tool machine) (T.workers tool machine <> [])
        (reaches tool machine (arguments tool)))
    pairs

let test_every_argument_offered_is_taken_somewhere () =
  List.iter
    (fun tool ->
      List.iter
        (fun (name, _) ->
          check bool (T.name tool ^ " takes " ^ name) true
            (List.exists
               (fun machine -> reaches tool machine (arguments ~beside:name tool))
               Lane.all))
        (offered tool))
    T.all

(* Each worker tool is behind one of these, so merging leaves none unreachable. *)
let test_no_worker_tool_is_left_out () =
  let reached = List.concat_map (fun (tool, machine) -> T.workers tool machine) pairs in
  List.iter
    (fun worker -> check bool (T.worker_name worker) true (List.mem worker reached))
    (List.map (fun tool -> T.Dos tool) C.all_of_dos_tool
     @ List.map (fun tool -> T.Msx tool) Msx_tool.all)

(* ---------- what a call turns into ---------- *)

let asks tool machine fields =
  match T.call tool (on machine fields) with
  | Ok { worker; arguments } -> T.worker_name worker, arguments
  | Error why -> failf "%s is refused: %s" (label tool machine) why

let same_call what expected actual =
  let sorted = Yojson.Safe.sort in
  check (pair string string) what
    (fst expected, Yojson.Safe.to_string (sorted (snd expected)))
    (fst actual, Yojson.Safe.to_string (sorted (snd actual)))

let test_a_press_says_its_length_once () =
  let dos fields = asks T.Press Lane.Dos fields and msx fields = asks T.Press Lane.Msx fields in
  same_call "DOS without a length waits for the program"
    ("masc_dos_press", `Assoc [ keys [ "y" ] ])
    (dos [ keys [ "y" ] ]);
  same_call "a DOS length alone is the length of a tap's call"
    ("masc_dos_press", `Assoc [ keys [ "right"; "space" ]; "frames", `Int 60; "hold_frames", `Int 5 ])
    (dos [ keys [ "right"; "space" ]; "frames", `Int 60 ]);
  same_call "DOS taps in a row are taps"
    ("masc_dos_press", `Assoc [ keys [ "down"; "down" ]; "sequence", `Bool true; "hold_frames", `Int 5 ])
    (dos [ keys [ "down"; "down" ]; "sequence", `Bool true ]);
  same_call "a hold that is said stays"
    ("masc_dos_press", `Assoc [ keys [ "right" ]; "frames", `Int 60; "hold_frames", `Int 60 ])
    (dos [ keys [ "right" ]; "frames", `Int 60; "hold_frames", `Int 60 ]);
  same_call "false and null say what leaving out says"
    ("masc_dos_press", `Assoc [ keys [ "y" ] ])
    (dos [ keys [ "y" ]; "sequence", `Bool false; "frames", `Null ]);
  same_call "MSX has its own default length"
    ("masc_msx_press", `Assoc [ keys [ "space" ] ])
    (msx [ keys [ "space" ] ])

let test_text_goes_in_one_character_after_another () =
  same_call "DOS types it" ("masc_dos_type", `Assoc [ "text", `String "Saved 1" ])
    (asks T.Press Lane.Dos [ "text", `String "Saved 1" ]);
  same_call "MSX taps each key"
    ( "masc_msx_press"
    , `Assoc [ keys [ "a"; "space"; "1"; "return" ]; "sequence", `Bool true; "frames", `Int 12 ] )
    (asks T.Press Lane.Msx [ "text", `String "a 1\n"; "frames", `Int 12 ])

let test_a_load_names_its_program_the_same_way () =
  same_call "DOS" ("masc_dos_load", `Assoc [ "program", `String "samguk3"; "boot", `String "KOEI.COM" ])
    (asks T.Load Lane.Dos [ "program", `String "samguk3"; "boot", `String "KOEI.COM" ]);
  same_call "MSX calls it a cartridge"
    ("masc_msx_load", `Assoc [ "cart", `String "nemesis"; "sound_cartridge", `String "fmpac" ])
    (asks T.Load Lane.Msx [ "program", `String "nemesis"; "sound_cartridge", `String "fmpac" ])

(* Nothing is quietly left out: what the machine cannot do is not done in part. *)
let test_what_the_machine_cannot_do_is_refused () =
  List.iter
    (fun (what, tool, arguments) ->
      check bool what true (Result.is_error (T.call tool arguments)))
    [ "no machine", T.Screen, `Assoc []
    ; "a machine there is not", T.Screen, `Assoc [ "machine", `String "amiga" ]
    ; "neither keys nor text", T.Press, on Lane.Dos []
    ; "keys and text", T.Press, on Lane.Dos [ keys [ "a" ]; "text", `String "a" ]
    ; "a length for text DOS waits through", T.Press, on Lane.Dos [ "text", `String "a"; "frames", `Int 9 ]
    ; "a picture MSX does not add", T.Press, on Lane.Msx [ keys [ "a" ]; "include_frame", `Bool true ]
    ; "a capital on MSX", T.Press, on Lane.Msx [ "text", `String "Ab" ]
    ; "a character MSX has no key for", T.Press, on Lane.Msx [ "text", `String "\xea\xb0\x80" ]
    ; "an MSX argument on DOS", T.Load, on Lane.Dos [ "program", `String "a"; "sound_cartridge", `String "fmpac" ]
    ; "a DOS argument on MSX", T.Load, on Lane.Msx [ "program", `String "a"; "boot", `String "b" ]
    ; "a load of nothing", T.Load, on Lane.Dos []
    ; "the worker's own unit of time", T.Step, on Lane.Dos [ "steps", `Int 1000 ]
    ]

(* ---------- what one caller is offered ---------- *)

let export ?(callers = Types.Any_caller) ?(reads = []) name =
  let tool =
    match
      Mcp_protocol.Mcp_types.tool_of_yojson
        (`Assoc [ "name", `String name; "description", `String name; "inputSchema", schema name ])
    with
    | Ok tool -> tool
    | Error why -> fail why in
  let owner =
    Export.create_owner ~installation_id:name ~package_id:name ~instance_id:name in
  let owner = Export.naming_reads owner ~operator_owned:true ~read_tools:reads in
  Export.create ~owner:(Export.with_tool_callers owner callers) ~tool

let machines (served : T.served) =
  served.definition.input_schema |> U.member "properties" |> U.member "machine"
  |> U.member "enum" |> U.to_list |> List.map U.to_string |> List.sort String.compare

let offers exports = List.map (fun served -> T.served_name served, machines served) (T.merge exports)
let offer = list (pair string (list string))

let test_a_tool_lists_the_machines_the_caller_reaches () =
  let dos = export "masc_dos_screen" and msx = export "masc_msx_screen" in
  check offer "both" [ "masc_machine_screen", [ "dos"; "msx" ] ] (offers [ dos; msx ]);
  check offer "one" [ "masc_machine_screen", [ "dos" ] ] (offers [ dos ]);
  check offer "nothing attached" [] (offers []);
  check offer "text alone is still a press of DOS" [ "masc_machine_press", [ "dos" ] ]
    (offers [ export "masc_dos_type" ]);
  (* A package for Keepers only would lose that in a tool anyone may call. *)
  let narrow = export ~callers:Types.Keeper_only "masc_msx_screen" in
  check bool "a narrower package keeps its own tool" false (T.merges narrow);
  check offer "and is not behind the shared one" [ "masc_machine_screen", [ "dos" ] ]
    (offers [ dos; narrow ])

let screen_of exports =
  match T.merge exports with
  | [ served ] -> served
  | served -> failf "one tool was expected, not %d" (List.length served)

let test_a_call_goes_to_the_machine_it_names () =
  let dos = export "masc_dos_screen" and msx = export "masc_msx_screen" in
  let served = screen_of [ dos; msx ] in
  let reached machine =
    match T.route served (on machine []) with
    | Ok (export, _) -> export
    | Error _ -> fail "an attached machine did not answer" in
  check bool "DOS" true (reached Lane.Dos == dos);
  check bool "MSX" true (reached Lane.Msx == msx)

let starting name : Unready.t =
  { installation = name ^ "-installation"; instance_id = name; package_id = name
  ; declared_tools = [ name ]; tool_callers = Types.Any_caller
  ; service = Types.Mcp_tools; reason = Unready.Starting }

(* The caller of a machine that is not there learns which one and why, and not
   about another machine's trouble. *)
let test_a_machine_that_cannot_answer_says_why () =
  let served = screen_of [ export "masc_dos_screen" ] in
  let refusal =
    match T.route served (on Lane.Msx []) with
    | Error refusal -> refusal
    | Ok _ -> fail "a machine that is not attached answered" in
  check bool "the refusal is about MSX" true
    (match refusal with
     | T.Not_served { machine = Lane.Msx; worker } -> String.equal worker "masc_msx_screen"
     | T.Not_served { machine = Lane.Dos; worker = _ } | T.Invalid _ -> false);
  let why unready = T.refusal_message ~conflicts:[] ~unready served refusal in
  let says unready about =
    String_util.contains_substring (why unready) (Unready.message about) in
  let msx = starting "masc_msx_screen" and other = starting "masc_dos_load" in
  check bool "its own state is passed on" true (says [ msx; other ] msx);
  check bool "another's is not" false (says [ msx; other ] other)

let test_an_effect_is_as_wide_as_the_widest_machine () =
  let reading = export ~reads:[ "masc_dos_screen" ] "masc_dos_screen" in
  let writing = export "masc_msx_screen" in
  check bool "a tool over one machine is what that machine's is" true
    (T.effect_kind (screen_of [ reading ]) = Export.effect_kind reading);
  check bool "the two do differ" false (Export.effect_kind reading = Export.effect_kind writing);
  check bool "a tool over both writes" true
    (T.effect_kind (screen_of [ reading; writing ]) = Outside_text_laws.Writes_outside)

let () =
  run "Machine_tools"
    [ ( "schemas"
      , [ test_case "a tool reaches every machine that has it" `Quick
            test_a_tool_reaches_every_machine_that_has_it
        ; test_case "every argument offered is taken somewhere" `Quick
            test_every_argument_offered_is_taken_somewhere
        ; test_case "no worker tool is left out" `Quick test_no_worker_tool_is_left_out
        ] )
    ; ( "calls"
      , [ test_case "a press says its length once" `Quick test_a_press_says_its_length_once
        ; test_case "text goes in one character after another" `Quick
            test_text_goes_in_one_character_after_another
        ; test_case "a load names its program the same way" `Quick
            test_a_load_names_its_program_the_same_way
        ; test_case "what the machine cannot do is refused" `Quick
            test_what_the_machine_cannot_do_is_refused
        ] )
    ; ( "one caller"
      , [ test_case "a tool lists the machines the caller reaches" `Quick
            test_a_tool_lists_the_machines_the_caller_reaches
        ; test_case "a call goes to the machine it names" `Quick
            test_a_call_goes_to_the_machine_it_names
        ; test_case "a machine that cannot answer says why" `Quick
            test_a_machine_that_cannot_answer_says_why
        ; test_case "an effect is as wide as the widest machine" `Quick
            test_an_effect_is_as_wide_as_the_widest_machine
        ] )
    ]
;;
