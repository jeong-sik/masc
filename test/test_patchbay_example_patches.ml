(* The example patches under docs/examples/patches are the first thing a person
   copies into the rack. The dashboard test reads them with its own copy of the
   server's rules. This test reads them with the server's own parser and the
   server's table of what rings a jack. *)

module Toml = Patchbay_toml
module FC = Patchbay_first_class

let examples_dir = "../docs/examples/patches"

let example_names () =
  Sys.readdir examples_dir |> Array.to_list
  |> List.filter (fun name -> Filename.check_suffix name ".toml")
  |> List.sort String.compare

let read_file path = In_channel.with_open_bin path In_channel.input_all

let parse_example name =
  let id = Filename.remove_extension name in
  match Toml.parse_toml ~id (read_file (Filename.concat examples_dir name)) with
  | Ok doc -> doc
  | Error error ->
      Alcotest.failf "%s does not parse: %s" name
        (Toml.parse_error_to_string error)

let test_the_directory_holds_example_patches () =
  Alcotest.(check bool)
    "a missing directory or an empty one would let every other test pass"
    true
    (example_names () <> [])

let test_every_example_parses_with_the_server_parser () =
  List.iter (fun name -> ignore (parse_example name)) (example_names ())

let test_an_example_written_out_and_read_back_is_the_same_patch () =
  List.iter
    (fun name ->
      let doc = parse_example name in
      let rendered = Toml.to_toml_string doc in
      match Toml.parse_toml ~id:doc.Toml.id rendered with
      | Error error ->
          Alcotest.failf "%s: the written patch does not parse: %s" name
            (Toml.parse_error_to_string error)
      | Ok reparsed ->
          Alcotest.(check string)
            (name ^ " writes the same text twice")
            rendered
            (Toml.to_toml_string reparsed);
          Alcotest.(check bool)
            (name ^ " reads back as the same patch")
            true (reparsed = doc))
    (example_names ())

(* A utility (join, gate, switch) fires from inside the engine, so the table of
   event producers has no entry for it. Every other module is an event source.
   Each constructor is named so that a new kind of module has to say which of
   the two it is. *)
let is_event_source (addr : FC.module_addr) =
  match addr with
  | FC.Mod_utility _ -> false
  | FC.Mod_keeper _ | FC.Mod_group _ | FC.Mod_goal _ | FC.Mod_tasks
  | FC.Mod_verifier | FC.Mod_fusion _ | FC.Mod_board _ | FC.Mod_schedule _
  | FC.Mod_connector _ | FC.Mod_addon _ | FC.Mod_tool _ | FC.Mod_artifacts
  | FC.Mod_candle ->
      true

(* [stalled] is raised by the engine when a delivery makes no progress
   ([Patchbay_engine.route_envelope ~stalled_only]), not by a producer, so the
   producer table has no entry for it either. *)
let rung_by_the_engine (jack : FC.out_jack) =
  (not (is_event_source jack.FC.owner))
  || FC.equal_out_port jack.FC.port FC.Out_stalled

let test_every_cable_starts_from_a_jack_something_rings () =
  let silent =
    List.concat_map
      (fun name ->
        let doc = parse_example name in
        List.filter_map
          (fun (cable : Patchbay_signal.cable) ->
            if
              rung_by_the_engine cable.from_jack
              || Patchbay_producer.produces cable.from_jack
            then None
            else
              Some
                (Printf.sprintf "%s: cable %s starts from %s" name cable.id
                   (FC.out_jack_to_string cable.from_jack)))
          doc.Toml.cables)
      (example_names ())
  in
  Alcotest.(check (list string))
    "cables that start from a jack nothing rings" [] silent

let () =
  Alcotest.run "patchbay_example_patches"
    [ ( "docs/examples/patches"
      , [ Alcotest.test_case "the directory holds example patches" `Quick
            test_the_directory_holds_example_patches
        ; Alcotest.test_case "every example parses with the server parser"
            `Quick test_every_example_parses_with_the_server_parser
        ; Alcotest.test_case
            "an example written out and read back is the same patch" `Quick
            test_an_example_written_out_and_read_back_is_the_same_patch
        ; Alcotest.test_case
            "every cable starts from a jack something rings" `Quick
            test_every_cable_starts_from_a_jack_something_rings
        ] )
    ]
