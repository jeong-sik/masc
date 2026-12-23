(* A Fusion seat names an order, as a Keeper does. A rename of the order takes
   its seats along, and the order cannot go while a seat names it, whichever
   road saves the file. Each refusal is checked against the bytes on disk, not
   only the returned error. *)

open Alcotest

let fixture =
  {|# operator note above everything
[runtime]
default = "stub"

[runtime.orders.stub]
steps = [{ service = "stub-http", model = "stub-model" }]

[runtime.orders.alt]
steps = [{ service = "stub-http", model = "stub-alt" }]

[runtime.orders.both]
steps = [{ service = "stub-http", model = "stub-model" }, { service = "stub-http", model = "stub-alt" }]

[providers.stub-http]
display-name = "Stub HTTP"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:9/v1"

[runtime.services.stub-http.models.stub-model]
max-context = 200000
tools-support = true
streaming = true

[runtime.services.stub-http.models.stub-alt]
max-context = 200000
tools-support = true
streaming = true

[fusion]
enabled = true

# the trio note
[fusion.presets.trio]
panel = ["stub", "alt"]
# judge note
judge = "stub"
panel_system_prompt = "Answer."
judge_system_prompt = "Judge."

[fusion.presets.spare]
panel = ["stub"]
judge = "stub"
panel_system_prompt = "Answer."
judge_system_prompt = "Judge."
|}
;;

let read path =
  let channel = open_in_bin path in
  Fun.protect
    ~finally:(fun () -> close_in channel)
    (fun () -> really_input_string channel (in_channel_length channel))
;;

(* Boot tolerates a runtime whose models the AGENT_CORE catalog does not know;
   a commit does not, and every edit here commits. The fixture's models are
   declared to the catalog so the write reaches the seats rather than stopping
   at the catalog gate. *)
let model_catalog =
  {|
[[models]]
model_id = "stub-model"
provider_name = "stub-http"
base = "openai_chat"
max_context_tokens = 200000
supports_tools = true

[[models]]
model_id = "stub-alt"
provider_name = "stub-http"
base = "openai_chat"
max_context_tokens = 200000
supports_tools = true
|}
;;

let write_file path content =
  let channel = open_out_bin path in
  Fun.protect ~finally:(fun () -> close_out channel) (fun () -> output_string channel content)
;;

let with_model_catalog f =
  let previous = Llm_provider.Catalog_snapshot.current () in
  let path = Filename.temp_file "fusion-seats-models" ".toml" in
  Fun.protect
    ~finally:(fun () ->
      (Llm_provider.Catalog_snapshot.publish previous);
      try Sys.remove path with
      | Sys_error _ -> ())
    (fun () ->
       write_file path model_catalog;
       match Llm_provider.Model_catalog.load_file path with
       | Error detail -> failf "test AGENT_CORE model catalog must load: %s" detail
       | Ok catalog ->
         (Llm_provider.Catalog_snapshot.publish (Masc_test_deps.admit_catalogs ~models:(Some (catalog)) ~providers:(None)));
         f ())
;;

let with_config ?(more = "") f =
  with_model_catalog @@ fun () ->
  let snapshot = Runtime.For_testing.snapshot () in
  let dir = Filename.temp_dir "fusion-seats" "" in
  let path = Filename.concat dir "runtime.toml" in
  write_file path (fixture ^ more);
  Fun.protect
    ~finally:(fun () -> Runtime.For_testing.restore snapshot)
    (fun () ->
       match Runtime.init_default ~config_path:path with
       | Error detail -> failf "fixture runtime must initialize: %s" detail
       | Ok () -> f path)
;;

let revision path =
  match Runtime.load_config_observation ~runtime_config_path:path () with
  | Ok observation -> Runtime.config_source_revision_to_string observation.source_revision
  | Error detail -> failf "observation: %s" detail
;;

let preset_named path name =
  match Fusion_config.of_toml (Otoml.Parser.from_string (read path)) with
  | Error errors ->
    failf "written config must load: %s"
      (String.concat "; " (List.map Fusion_config.config_error_message errors))
  | Ok policy ->
    (match Fusion_policy.find_preset policy name with
     | Some validated -> Fusion_policy.Validated_preset.preset validated
     | None -> failf "preset %s must exist" name)
;;

let save_preset path (preset : Fusion_policy.preset) =
  let validated =
    match Fusion_policy.Validated_preset.of_preset preset with
    | Ok validated -> validated
    | Error invalid ->
      failf "preset %s %s" preset.name (Fusion_policy.Validated_preset.invalid_to_string invalid)
  in
  match Fusion_config_writer.upsert_preset (read path) validated with
  | Error error -> failf "seating %s: %s" preset.name (Fusion_config_writer.error_message error)
  | Ok text ->
    (match Runtime.save_config_text ~runtime_config_path:path text with
     | Ok (_ : Runtime.config_commit_receipt) -> ()
     | Error detail -> failf "seating %s: %s" preset.name detail)
;;

(* A preset naming a route at each kind of seat: a panel member, the judge and
   a first judge. *)
let first_judge jmodel : Fusion_policy.judge_spec =
  { jmodel
  ; jlabel = ""
  ; jsystem_prompt = "First."
  ; jweb_tools = false
  ; jmax_output_tokens = None
  ; jtimeout_s = None
  }
;;

let seats_on ~route ~panel ~judge ~judges (trio : Fusion_policy.preset) =
  let pick named other = if named then route else other in
  { trio with
    Fusion_policy.panels =
      List.map
        (fun (group : Fusion_policy.panel_group) ->
           { group with
             models = [ pick panel "stub"; "alt" ]
           })
        trio.panels
  ; judge = pick judge "stub"
  ; judges = [ first_judge (pick judges "stub"); first_judge "alt" ]
  }
;;

let seat_trio ~route path =
  let trio =
    seats_on ~route ~panel:true ~judge:true ~judges:true (preset_named path "trio")
  in
  save_preset path trio;
  trio
;;

let contains text needle =
  let n = String.length needle and h = String.length text in
  let rec go i = i + n <= h && (String.equal (String.sub text i n) needle || go (i + 1)) in
  go 0
;;

(* The order of the fixture that the seats name. *)
let order = "both"

let change path changes =
  match
    Runtime.edit_models ~runtime_config_path:path ~expected_source_revision:(revision path)
      changes
  with
  | Ok (_ : Runtime.models_edit) -> Ok ()
  | Error (Runtime.Models_refused refusals) ->
    Error (String.concat "; " (List.map Runtime_models_wire.refusal_text refusals))
  | Error (Runtime.Models_edit_failed detail) -> Error detail
  | Error (Runtime.Models_source_conflict _) -> Error "the file is not the one that was read"
;;

let create path id =
  let step : Runtime_schema.order_step =
    { service = Runtime_service.of_name "stub-http"
    ; model = "stub-alt"
    ; effort = None
    ; thinking = None
    ; accounts = None
    ; request = []
    }
  in
  change path
    [ Runtime_models_edit.Set_order { Runtime_models_edit.id; steps = [ step ]; max_context = None } ]
;;

let rename path id ~name = change path [ Runtime_models_edit.Rename_order { order = id; name } ]
let remove path id = change path [ Runtime_models_edit.Remove_order id ]

let test_a_rename_rewrites_fusion_seats () =
  with_config (fun path ->
    let trio = seat_trio ~route:order path in
    let keeper = "edgar.a.poe" in
    let keeper_name =
      match Keeper_id.Keeper_name.of_string keeper with
      | Ok name -> name
      | Error detail -> failf "the Keeper's name: %s" detail
    in
    let new_id = "arbiter.primary" in
    (match
       change path
         [ Runtime_models_edit.Assign { keepers = [ keeper_name ]; order = Some order }
         ; Runtime_models_edit.Set_default order
         ]
     with
     | Ok () -> ()
     | Error detail -> failf "assigning the seated order: %s" detail);
    (match rename path order ~name:new_id with
     | Ok () -> ()
     | Error detail -> failf "rename refused: %s" detail);
    check (testable Fusion_policy.pp_preset Fusion_policy.equal_preset)
      "every seat on the order took the new name"
      (seats_on ~route:new_id ~panel:true ~judge:true ~judges:true trio)
      (preset_named path "trio");
    check bool "no seat names the old order" false
      (contains (read path) (Printf.sprintf "%S" order));
    let declared =
      match Runtime_toml.parse_string (read path) with
      | Ok declared -> declared
      | Error _ -> fail "the combined rename wrote invalid runtime TOML"
    in
    check (option string) "the Keeper with a dot in its name follows the order" (Some new_id)
      (List.assoc_opt keeper declared.keeper_assignments);
    check (option string) "the default follows the same order" (Some new_id)
      declared.default_runtime_id;
    check (option string) "the running Keeper assignment follows the committed rename"
      (Some new_id) (Runtime.runtime_id_for_keeper keeper);
    check string "the running default is the same renamed order" new_id
      (Runtime.get_default_route ());
    match Runtime.resolve_assignment new_id with
    | `Lane lane ->
      check (list string) "the renamed order calls the same models, in order"
        [ "stub-http.stub-model"; "stub-http.stub-alt" ]
        (Runtime_lane.ordered_candidates lane)
    | `Missing | `Unavailable _ -> fail "the committed renamed order does not resolve")
;;

let test_a_removal_is_refused_while_a_seat_names_it () =
  with_config (fun path ->
    let (_ : Fusion_policy.preset) = seat_trio ~route:order path in
    let before = read path in
    (match remove path order with
     | Ok () -> fail "the order a Fusion seat names was removed"
     | Error detail ->
       List.iter
         (fun seat ->
            check bool ("the refusal names " ^ seat) true (contains detail seat))
         [ "[fusion.presets.trio].panel"
         ; "[fusion.presets.trio].judge"
         ; "[fusion.presets.trio].judges"
         ]);
    check string "file untouched" before (read path))
;;

let replace_once text needle by =
  let n = String.length needle and h = String.length text in
  let rec find i =
    if i + n > h then failf "the text has no %S" needle
    else if String.equal (String.sub text i n) needle then i
    else find (i + 1)
  in
  let at = find 0 in
  String.sub text 0 at ^ by ^ String.sub text (at + n) (h - at - n)
;;

let without text needle = replace_once text needle ""

(* Put [line] into spare, under its header, and write the file. *)
let into_spare path line =
  let header = "[fusion.presets.spare]\n" in
  let edited = replace_once (read path) header (header ^ line) in
  write_file path edited;
  edited
;;

(* The seats are read without validating the presets, so an invalid preset
   elsewhere -- spare's quorum above its one seat -- does not hide trio's
   seats. An order no seat names is renamed and removed; one trio seats is
   refused by the removal with the seats named, and by the rename, which must
   rewrite the seats through the Fusion writer, with the load error named. *)
let test_an_invalid_preset_elsewhere_does_not_hide_the_seats () =
  with_config (fun path ->
    let (_ : Fusion_policy.preset) = seat_trio ~route:order path in
    let broken = into_spare path "min_answered = 9\n" in
    (match remove path order with
     | Ok () -> fail "the order a Fusion seat names was removed"
     | Error detail ->
       check bool "remove names trio's judge seat" true
         (contains detail "[fusion.presets.trio].judge"));
    (match rename path order ~name:"arbiter" with
     | Ok () -> fail "a rename rewrote seats of a [fusion] that does not load"
     | Error detail ->
       check bool "rename names the load error" true
         (contains detail
            (Fusion_config.config_error_message
               (Fusion_config.Invalid_min_answered ("spare", 9)))));
    check string "file untouched" broken (read path);
    (* An order no seat names: every edit goes through. *)
    List.iter
      (fun (label, result) ->
         match result () with
         | Ok () -> ()
         | Error detail -> failf "%s the order no seat names: %s" label detail)
      [ ("creating", fun () -> create path "unseated")
      ; ("renaming", fun () -> rename path "unseated" ~name:"other")
      ; ("removing", fun () -> remove path "other")
      ])
;;

(* A [fusion] value of the wrong TOML type -- spare's [web_tools] as a string
   -- hides every seat, so no edit can know which ones name the order; both
   refuse rather than guess none do. *)
let test_edits_refuse_while_the_seats_cannot_be_read () =
  with_config (fun path ->
    let broken = into_spare path "web_tools = \"yes\"\n" in
    let refused label result =
      match result with
      | Ok () -> failf "%s went through with the seats unreadable" label
      | Error detail ->
        check bool (label ^ " names the cause") true
          (contains detail "the seats of [fusion] cannot be read")
    in
    refused "remove" (remove path order);
    refused "rename" (rename path order ~name:"arbiter");
    check string "file untouched" broken (read path))
;;

let order_table =
  {|[runtime.orders.both]
steps = [{ service = "stub-http", model = "stub-model" }, { service = "stub-http", model = "stub-alt" }]
|}
;;

(* The raw save path meets the seats too. Deleting only the order in a hand
   edit, with trio seated on it, is refused by the preview and the save, and
   the file keeps the order; before, it saved and every trio run failed with
   unknown_route. Once no seat names the order, the same deletion saves, so the
   refusal is the seat check and not something else in the text. *)
let test_a_raw_save_is_refused_while_a_seat_names_the_removed_order () =
  with_config (fun path ->
    let trio = seat_trio ~route:order path in
    let before = read path in
    let edited = without before order_table in
    let names_the_seats label detail =
      List.iter
        (fun seat ->
           check bool (label ^ " names " ^ seat) true
             (contains detail (seat ^ ", which names \"both\", with unknown_route")))
        [ "[fusion.presets.trio].panel"
        ; "[fusion.presets.trio].judge"
        ; "[fusion.presets.trio].judges"
        ]
    in
    (match Runtime.validate_config_text ~runtime_config_path:path edited with
     | Ok () -> fail "the preview accepted an order a Fusion seat names going away"
     | Error detail -> names_the_seats "preview" detail);
    (match Runtime.save_config_text ~runtime_config_path:path edited with
     | Ok _ -> fail "a raw save removed an order a Fusion seat names"
     | Error detail -> names_the_seats "save" detail);
    check string "file untouched" before (read path);
    save_preset path (seats_on ~route:"stub" ~panel:true ~judge:true ~judges:true trio);
    match Runtime.save_config_text ~runtime_config_path:path (without (read path) order_table) with
    | Ok _ -> ()
    | Error detail -> failf "removing an order no seat names by hand: %s" detail)
;;

(* A seat that already did not resolve on disk -- written by hand, past every
   writer -- does not block an unrelated save, the way an unchanged broken
   [fusion] does not, and neither does re-spacing its route. A save that adds
   a second unresolved seat is refused and names only the new one. *)
let test_a_seat_already_broken_on_disk_does_not_block_other_saves () =
  with_config (fun path ->
    let ghost =
      replace_once (read path) "# judge note\njudge = \"stub\"\n"
        "# judge note\njudge = \"ghost\"\n"
    in
    write_file path ghost;
    check string "trio's judge is the ghost on disk" "ghost" (preset_named path "trio").judge;
    (match
       Runtime.save_config_text ~runtime_config_path:path ("# an unrelated note\n" ^ ghost)
     with
     | Ok _ -> ()
     | Error detail -> failf "a seat already broken blocked an unrelated save: %s" detail);
    (* A run trims a seat before it resolves it, so re-spacing the broken
       route is the same broken seat, not a new one. *)
    (match
       Runtime.save_config_text ~runtime_config_path:path
         (replace_once (read path) "judge = \"ghost\"\n" "judge = \" ghost \"\n")
     with
     | Ok _ -> ()
     | Error detail -> failf "re-spacing a seat already broken was refused: %s" detail);
    check string "the re-spaced ghost is on disk" " ghost " (preset_named path "trio").judge;
    let before = read path in
    let phantom =
      replace_once before "[fusion.presets.spare]\npanel = [\"stub\"]\n"
        "[fusion.presets.spare]\npanel = [\"phantom\"]\n"
    in
    (match Runtime.save_config_text ~runtime_config_path:path phantom with
     | Ok _ -> fail "a save added a seat that resolves to nothing"
     | Error detail ->
       check bool "the refusal names the new seat" true
         (contains detail
            "[fusion.presets.spare].panel, which names \"phantom\", with unknown_route");
       check bool "the refusal leaves the seat already broken out" false
         (contains detail "ghost"));
    check string "file untouched" before (read path))
;;

(* The key file of [keyless] is gone and only a seat of Fusion calls the
   account. The strict load of the fixture goes through, because no chat waits
   for it. With Fusion off nobody calls the account and the table goes without
   it, but the seat still names what the file declares, so the save that turns
   Fusion off goes through too. *)
let test_fusion_turns_off_with_a_seat_on_an_account_without_its_key () =
  with_config
    ~more:
      {|
[providers.keyless]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:9/v1"

[providers.keyless.credentials]
type = "file"
path = "/nowhere/no-such-key"

[models.gone]
max-context = 200000

[keyless.gone]

[fusion.presets.solo]
panel = ["stub"]
judge = "keyless.gone"
panel_system_prompt = "Answer."
judge_system_prompt = "Judge."
|}
    (fun path ->
       let called () =
         List.map
           (fun (at_fault : Runtime_account_admission.at_fault) ->
              at_fault.provider.id, at_fault.called)
           (Runtime.accounts_passed_over ())
       in
       check (list (pair string bool)) "a seat of Fusion calls it" [ "keyless", true ] (called ());
       let off =
         replace_once (read path) "[fusion]\nenabled = true\n" "[fusion]\nenabled = false\n"
       in
       (match Runtime.save_config_text ~runtime_config_path:path off with
        | Ok (_ : Runtime.config_commit_receipt) -> ()
        | Error detail -> failf "turning Fusion off: %s" detail);
       check (list (pair string bool)) "nobody calls it any more" [ "keyless", false ] (called ()))
;;

(* A run trims a seat before it resolves it, so a padded seat names the order
   too: the rename rewrites it and the removal refuses on it. The refusal is
   the server's own sentence, pinned here word for word. *)
let test_a_padded_seat_names_the_order () =
  with_config (fun path ->
    let padded = " " ^ order ^ " " in
    save_preset path { (preset_named path "trio") with Fusion_policy.judge = padded };
    check string "the padded seat is on disk" padded (preset_named path "trio").judge;
    (match remove path order with
     | Ok () -> fail "the order a padded seat names was removed"
     | Error detail ->
       check string "the server's refusal"
         (Printf.sprintf "order %S is in use by [fusion.presets.trio].judge" order)
         detail);
    (match rename path order ~name:"arbiter" with
     | Ok () -> ()
     | Error detail -> failf "rename refused: %s" detail);
    check string "the padded seat took the new name" "arbiter" (preset_named path "trio").judge)
;;

(* A preset the Fusion writer cannot address -- here, inline [judges] --
   refuses the rename, and the refusal says the rename reached it. *)
let test_an_unaddressable_seat_refuses_the_rename () =
  with_config (fun path ->
    let marker = "judge = \"stub\"\n" in
    let text = read path in
    (* The first such line is trio's: the fixture writes trio before spare. *)
    let at =
      let n = String.length marker in
      let rec find i =
        if i + n > String.length text then fail "fixture has no trio judge line"
        else if String.equal (String.sub text i n) marker then i
        else find (i + 1)
      in
      find 0
    in
    let seated =
      String.sub text 0 at
      ^ marker
      ^ Printf.sprintf "judges = [ { model = %S, system_prompt = \"First.\" } ]\n" order
      ^ String.sub text (at + String.length marker)
          (String.length text - at - String.length marker)
    in
    write_file path seated;
    check string "the inline seat loads" order
      (match (preset_named path "trio").judges with
       | [ judge ] -> judge.jmodel
       | _ -> fail "trio must read one inline first judge");
    (match rename path order ~name:"arbiter" with
     | Ok () -> fail "a rename rewrote a preset the writer cannot address"
     | Error detail ->
       check bool "the refusal says the rename reached the preset" true
         (contains detail (Printf.sprintf "%S rewrites a seat of preset trio" order)));
    check string "file untouched" seated (read path))
;;

let () =
  run
    "Fusion seats follow orders"
    [ ( "seats"
      , [ test_case "a rename carries assignments, default and Fusion seats together" `Quick
            test_a_rename_rewrites_fusion_seats
        ; test_case "a removal is refused while a seat names the order" `Quick
            test_a_removal_is_refused_while_a_seat_names_it
        ; test_case "a padded seat names the order" `Quick test_a_padded_seat_names_the_order
        ; test_case "an unaddressable seat refuses the rename" `Quick
            test_an_unaddressable_seat_refuses_the_rename
        ; test_case "an invalid preset elsewhere does not hide the seats" `Quick
            test_an_invalid_preset_elsewhere_does_not_hide_the_seats
        ; test_case "edits refuse while the seats cannot be read" `Quick
            test_edits_refuse_while_the_seats_cannot_be_read
        ; test_case "a raw save is refused while a seat names the removed order" `Quick
            test_a_raw_save_is_refused_while_a_seat_names_the_removed_order
        ; test_case "a seat already broken on disk does not block other saves" `Quick
            test_a_seat_already_broken_on_disk_does_not_block_other_saves
        ; test_case "Fusion turns off with a seat on an account without its key" `Quick
            test_fusion_turns_off_with_a_seat_on_an_account_without_its_key
        ] )
    ]
;;
