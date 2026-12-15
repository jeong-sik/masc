(* Check that the repository's seed still parses on a fresh installation. *)
let repo_root () =
  (* The test runs from its dune build directory, so walk up to the checkout. *)
  let rec up dir depth =
    if depth = 0 then None
    else if Sys.file_exists (Filename.concat dir "dune-project") then Some dir
    else up (Filename.dirname dir) (depth - 1)
  in
  up (Sys.getcwd ()) 12

let test_seed_runtime_toml_parses () =
  match repo_root () with
  | None -> Alcotest.fail "could not locate the repository root from the test cwd"
  | Some root ->
    let path = Filename.concat (Filename.concat root "config") "runtime.toml" in
    Alcotest.(check bool)
      (Printf.sprintf "%s exists" path)
      true
      (Sys.file_exists path);
    (match Fusion_config.of_toml (Otoml.Parser.from_file path) with
     | Ok _ -> ()
     | Error errors ->
       Alcotest.failf "the seed config does not parse: %d error(s)" (List.length errors))
;;

let test_seed_runtime_toml_declares_the_presets_it_names () =
  (* A config that parses but names a default preset it does not define is the
     same drift one layer down. *)
  match repo_root () with
  | None -> Alcotest.fail "could not locate the repository root from the test cwd"
  | Some root ->
    let path = Filename.concat (Filename.concat root "config") "runtime.toml" in
    (match Fusion_config.of_toml (Otoml.Parser.from_file path) with
     | Error _ -> Alcotest.fail "the seed config must parse before this check"
     | Ok policy ->
       let default = policy.Fusion_policy.default_preset in
       Alcotest.(check bool)
         (Printf.sprintf "the default preset %S is defined" default)
         true
         (List.exists
            (fun (preset : Fusion_policy.Validated_preset.t) ->
              String.equal (preset :> Fusion_policy.preset).Fusion_policy.name default)
            policy.Fusion_policy.presets))
;;

(* The write API accepts a complete preset, including ordered judges. *)
let preset_fields =
  Yojson.Safe.from_string
    {|{
      "name":"quorum",
      "panels":[{"models":["pa","pb","pc"],"label":"team","system_prompt":"Answer",
                 "web_tools":false,"max_output_tokens":null,"timeout_s":null}],
      "judge":"meta-reducer","judge_system_prompt":"Reconcile",
      "judge_max_output_tokens":2048,"judge_timeout_s":30,
      "judges":[{"model":"judge-evidence","label":"evidence","system_prompt":"Check",
                 "web_tools":false,"max_output_tokens":null,"timeout_s":null},
                {"model":"judge-coverage","label":"coverage","system_prompt":"Compare",
                 "web_tools":true,"max_output_tokens":512,"timeout_s":2.5}],
      "min_answered":1
    }|}
  |> Yojson.Safe.Util.to_assoc
;;

let test_preset_write () =
  match Fusion_config_json.preset_of_yojson (`Assoc preset_fields) with
  | Error message -> Alcotest.fail message
  | Ok preset ->
    Alcotest.(check (list string)) "panel order" ["pa"; "pb"; "pc"]
      (List.concat_map (fun g -> g.Fusion_policy.models) preset.panels);
    Alcotest.(check (list string)) "judge order" ["judge-evidence"; "judge-coverage"]
      (List.map (fun j -> j.Fusion_policy.jmodel) preset.judges);
    Alcotest.(check (option (float 0.))) "numeric timeout" (Some 30.) preset.judge_timeout_s
;;

let test_preset_json_refuses_unknown_and_missing_keys () =
  let base = preset_fields in
  let refuses label fields =
    match Fusion_config_json.preset_of_yojson (`Assoc fields) with
    | Error _ -> ()
    | Ok _ -> Alcotest.failf "%s must be refused" label
  in
  refuses "an unknown key" (("temperature", `Float 0.2) :: base);
  refuses "a missing key" (List.remove_assoc "min_answered" base);
  refuses "a wrong type" (("min_answered", `String "1") :: List.remove_assoc "min_answered" base)
;;

let () =
  Alcotest.run "fusion_config_json"
    [ ( "seed_config"
      , [ Alcotest.test_case "config/runtime.toml parses" `Quick
            test_seed_runtime_toml_parses
        ; Alcotest.test_case "its default preset is defined" `Quick
            test_seed_runtime_toml_declares_the_presets_it_names
        ] )
    ; ( "of_yojson"
      , [ Alcotest.test_case "decodes a complete preset write" `Quick test_preset_write
        ; Alcotest.test_case "refuses unknown and missing keys" `Quick
            test_preset_json_refuses_unknown_and_missing_keys
        ] )
    ]
