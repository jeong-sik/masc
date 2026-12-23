(* Fusion_config_edit: one typed operation reaches runtime.toml through the
   config lock, or is refused with the file untouched. Each refusal is checked
   against the bytes on disk, not only the returned error. *)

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
   a commit does not, and every operation here commits. The fixture's models
   are declared to the catalog so the write reaches the fusion edit rather than
   stopping at the catalog gate. *)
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
  let path = Filename.temp_file "fusion-config-edit-models" ".toml" in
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
  let dir = Filename.temp_dir "fusion-config-edit" "" in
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

let apply path ?expected_revision operation =
  let expected_revision =
    match expected_revision with
    | Some revision -> revision
    | None -> revision path
  in
  Masc.Fusion_config_edit.apply ~runtime_config_path:path ~expected_revision operation
;;

let expect_refusal ~label ~code path operation =
  let before = read path in
  (match apply path operation with
   | Ok _ -> failf "%s: expected a refusal" label
   | Error error ->
     check string (label ^ ": error code") code (Masc.Fusion_config_edit.error_code error));
  check string (label ^ ": file untouched") before (read path)
;;

let test_upsert_writes_an_order_judge () =
  with_config (fun path ->
    let trio = preset_named path "trio" in
    let edited = { trio with Fusion_policy.judge = "both"; min_answered = 2 } in
    let before_revision = revision path in
    (match apply path (Masc.Fusion_config_edit.Upsert_preset edited) with
     | Ok receipt ->
       check bool "the commit names a new revision" false
         (String.equal before_revision
            (Runtime.config_source_revision_to_string
               receipt.Runtime.observation.source_revision))
     | Error error -> failf "upsert refused: %s" (Masc.Fusion_config_edit.error_message error));
    check (testable Fusion_policy.pp_preset Fusion_policy.equal_preset)
      "the preset reads back from disk" edited (preset_named path "trio");
    let text = read path in
    let contains needle =
      let n = String.length needle and h = String.length text in
      let rec go i = i + n <= h && (String.equal (String.sub text i n) needle || go (i + 1)) in
      go 0
    in
    check bool "the note above everything survives" true (contains "# operator note above everything");
    check bool "the judge note survives" true (contains "# judge note"))
;;

(* The dashboard sends the whole preset on every save, so saving one it did not
   change must not reformat the operator's file. *)
let test_unchanged_upsert_leaves_the_file () =
  with_config (fun path ->
    let before = read path in
    (match apply path (Masc.Fusion_config_edit.Upsert_preset (preset_named path "trio")) with
     | Ok _ -> ()
     | Error error ->
       failf "unchanged upsert refused: %s" (Masc.Fusion_config_edit.error_message error));
    check string "runtime.toml is byte-identical" before (read path))
;;

let test_stale_revision_is_refused () =
  with_config (fun path ->
    let trio = preset_named path "trio" in
    let before = read path in
    (match
       apply path ~expected_revision:"not-the-revision-on-disk"
         (Masc.Fusion_config_edit.Upsert_preset { trio with Fusion_policy.judge = "both" })
     with
     | Error Masc.Fusion_config_edit.Configuration_changed -> ()
     | Error error -> failf "unexpected error: %s" (Masc.Fusion_config_edit.error_message error)
     | Ok _ -> fail "a stale revision must not write");
    check string "file untouched" before (read path))
;;

let test_unknown_route_is_refused () =
  with_config (fun path ->
    let trio = preset_named path "trio" in
    expect_refusal ~label:"unknown judge route" ~code:"route_unresolved" path
      (Masc.Fusion_config_edit.Upsert_preset
         { trio with Fusion_policy.judge = "nope.not-configured" }))
;;

let test_invalid_preset_is_refused () =
  with_config (fun path ->
    let trio = preset_named path "trio" in
    expect_refusal ~label:"quorum above seats" ~code:"preset_invalid" path
      (Masc.Fusion_config_edit.Upsert_preset { trio with Fusion_policy.min_answered = 3 });
    expect_refusal ~label:"padded name" ~code:"name_invalid" path
      (Masc.Fusion_config_edit.Upsert_preset { trio with Fusion_policy.name = " trio" }))
;;

let test_rename_keeps_the_preset () =
  with_config (fun path ->
    (match
       apply path (Masc.Fusion_config_edit.Rename_preset { from = "trio"; target = "duo" })
     with
     | Ok _ -> ()
     | Error error -> failf "rename refused: %s" (Masc.Fusion_config_edit.error_message error));
    let duo = preset_named path "duo" in
    check string "renamed preset keeps its judge" "stub" duo.judge)
;;

(* The lane editor and the Fusion editor read one list of seats. A preset
   naming the fixture's lane at each kind of seat: a panel member, the judge
   and a first judge. *)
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
  (match apply path (Masc.Fusion_config_edit.Upsert_preset trio) with
   | Ok _ -> ()
   | Error error -> failf "seating trio: %s" (Masc.Fusion_config_edit.error_message error));
  trio
;;

let contains text needle =
  let n = String.length needle and h = String.length text in
  let rec go i = i + n <= h && (String.equal (String.sub text i n) needle || go (i + 1)) in
  go 0
;;

(* A route that seats can name, and who edits it. *)
type route =
  { kind : string
  ; id : string
  ; tables : string  (** What the fixture lacks of it. *)
  ; create : path:string -> string -> (unit, string) result
  ; rename : path:string -> string -> new_id:string -> (unit, string) result
  ; remove : path:string -> string -> (unit, string) result
  }

let change_order ~path change =
  match
    Runtime.edit_models ~runtime_config_path:path ~expected_source_revision:(revision path)
      [ change ]
  with
  | Ok (_ : Runtime.models_edit) -> Ok ()
  | Error (Runtime.Models_refused refusals) ->
    Error (String.concat "; " (List.map Runtime_models_wire.refusal_text refusals))
  | Error (Runtime.Models_edit_failed detail) -> Error detail
  | Error (Runtime.Models_source_conflict _) -> Error "the file is not the one that was read"
;;

let an_order =
  let step : Runtime_schema.order_step =
    { service = Runtime_service.of_name "stub-http"
    ; model = "stub-alt"
    ; effort = None
    ; thinking = None
    ; accounts = None
    ; request = []
    }
  in
  { kind = "order"
  ; id = "both"
  ; tables = ""
  ; create =
      (fun ~path id ->
        change_order ~path
          (Runtime_models_edit.Set_order
             { Runtime_models_edit.id; steps = [ step ]; max_context = None }))
  ; rename =
      (fun ~path id ~new_id ->
        change_order ~path (Runtime_models_edit.Rename_order { order = id; name = new_id }))
  ; remove = (fun ~path id -> change_order ~path (Runtime_models_edit.Remove_order id))
  }
;;

let a_lane =
  { kind = "lane"
  ; id = "fusion-judge"
  ; tables =
      "\n[runtime.lanes.fusion-judge]\n\
       candidates = [\"stub-http.stub-model\", \"stub-http.stub-alt\"]\n"
  ; create =
      (fun ~path lane_id ->
        Runtime.create_runtime_lane ~runtime_config_path:path ~lane_id
          ~runtime_ids:[ "stub-http.stub-alt" ] ()
        |> Result.map ignore)
  ; rename =
      (fun ~path lane_id ~new_id ->
        Runtime.rename_runtime_lane ~runtime_config_path:path ~lane_id ~new_lane_id:new_id ()
        |> Result.map ignore)
  ; remove =
      (fun ~path lane_id ->
        Runtime.remove_runtime_lane ~runtime_config_path:path ~lane_id () |> Result.map ignore)
  }
;;

let test_a_rename_rewrites_fusion_seats route () =
  with_config ~more:route.tables (fun path ->
    let trio = seat_trio ~route:route.id path in
    let keeper_name = "edgar.a.poe" in
    let new_id = "arbiter.primary" in
    (match Runtime.set_runtime_id_for_keeper ~runtime_config_path:path ~keeper_name
        ~runtime_id:route.id () with
     | Ok _ -> ()
     | Error detail -> failf "assigning the seated %s: %s" route.kind detail);
    (match Runtime.set_runtime_default ~runtime_config_path:path ~runtime_id:route.id () with
     | Ok _ -> ()
     | Error detail -> failf "setting the seated default: %s" detail);
    (match route.rename ~path route.id ~new_id with
     | Ok () -> ()
     | Error detail -> failf "rename refused: %s" detail);
    check (testable Fusion_policy.pp_preset Fusion_policy.equal_preset)
      "every seat on the route took the new name"
      (seats_on ~route:new_id ~panel:true ~judge:true ~judges:true trio)
      (preset_named path "trio");
    check bool "no seat names the old route" false
      (contains (read path) (Printf.sprintf "%S" route.id));
    let declared = match Runtime_toml.parse_string (read path) with
      | Ok declared -> declared
      | Error _ -> fail "the combined rename wrote invalid runtime TOML" in
    check (option string) "the persisted dotted Keeper assignment follows the route"
      (Some new_id) (List.assoc_opt keeper_name declared.keeper_assignments);
    check (option string) "the persisted default follows the same route"
      (Some new_id) declared.default_runtime_id;
    check (option (list string)) "the persisted route keeps its full candidate order"
      (Some ["stub-http.stub-model"; "stub-http.stub-alt"])
      (List.find_opt (fun (lane : Runtime_schema.lane_decl) -> lane.id = new_id)
         declared.lane_decls |> Option.map Runtime_schema.lane_runtime_ids);
    check (option string) "the running Keeper assignment follows the committed rename"
      (Some new_id) (Runtime.runtime_id_for_keeper keeper_name);
    check string "the running default is the same renamed route" new_id
      (Runtime.get_default_route ());
    (match Runtime.resolve_assignment new_id with
     | `Lane lane -> check (list string) "the renamed route resolves the original order"
         ["stub-http.stub-model"; "stub-http.stub-alt"] (Runtime_lane.ordered_candidates lane)
     | `Missing | `Unavailable _ -> fail "the committed renamed route does not resolve");
    (* The Fusion editor resolves every seat the way a run does, so saving
       trio again proves a run would find the renamed route. *)
    match apply path (Masc.Fusion_config_edit.Upsert_preset (preset_named path "trio")) with
    | Ok _ -> ()
    | Error error ->
      failf "a renamed seat does not resolve: %s" (Masc.Fusion_config_edit.error_message error))
;;

let test_a_removal_is_refused_while_a_seat_names_it route () =
  with_config ~more:route.tables (fun path ->
    let _ = seat_trio ~route:route.id path in
    let before = read path in
    (match route.remove ~path route.id with
     | Ok () -> failf "the %s a Fusion seat names was removed" route.kind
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

(* The writers read the seats without validating the presets, so an invalid
   preset elsewhere -- spare's quorum above its one seat -- does not hide
   trio's seats. A route no seat names is renamed and removed; a route trio
   seats is refused by remove with the seats named, and by rename, which must
   rewrite the seats through the Fusion writer, with the load error named. *)
let test_an_invalid_preset_elsewhere_does_not_hide_the_seats route () =
  with_config ~more:route.tables (fun path ->
    let _ = seat_trio ~route:route.id path in
    let broken = into_spare path "min_answered = 9\n" in
    (match route.remove ~path route.id with
     | Ok () -> failf "the %s a Fusion seat names was removed" route.kind
     | Error detail ->
       check bool "remove names trio's judge seat" true
         (contains detail "[fusion.presets.trio].judge"));
    (match route.rename ~path route.id ~new_id:"arbiter" with
     | Ok () -> fail "a rename rewrote seats of a [fusion] that does not load"
     | Error detail ->
       check bool "rename names the load error" true
         (contains detail
            (Fusion_config.config_error_message
               (Fusion_config.Invalid_min_answered ("spare", 9))));
       check bool "rename sends no one to a path that skips the seats" false
         (contains detail "config/raw"));
    check string "file untouched" broken (read path);
    (* A route no seat names: every edit goes through. *)
    List.iter
      (fun (label, result) ->
         match result () with
         | Ok () -> ()
         | Error detail -> failf "%s the %s no seat names: %s" label route.kind detail)
      [ ("creating", fun () -> route.create ~path "unseated")
      ; ("renaming", fun () -> route.rename ~path "unseated" ~new_id:"other")
      ; ("removing", fun () -> route.remove ~path "other")
      ])
;;

(* A [fusion] value of the wrong TOML type -- spare's [web_tools] as a string
   -- hides every seat, so no writer can know which ones name the route; both
   edits refuse rather than guess none do. *)
let test_edits_refuse_while_the_seats_cannot_be_read route () =
  with_config ~more:route.tables (fun path ->
    let broken = into_spare path "web_tools = \"yes\"\n" in
    let refused label result =
      match result with
      | Ok () -> failf "%s went through with the seats unreadable" label
      | Error detail ->
        check bool (label ^ " names the cause") true
          (contains detail "the seats of [fusion] cannot be read");
        check bool (label ^ " sends no one to a path that skips the seats") false
          (contains detail "config/raw")
    in
    refused "remove" (route.remove ~path route.id);
    refused "rename" (route.rename ~path route.id ~new_id:"arbiter");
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
    let trio = seat_trio ~route:"both" path in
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
    (match
       apply path
         (Masc.Fusion_config_edit.Upsert_preset
            (seats_on ~route:"stub" ~panel:true ~judge:true ~judges:true
               trio))
     with
     | Ok _ -> ()
     | Error error -> failf "unseating trio: %s" (Masc.Fusion_config_edit.error_message error));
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
       (match
          apply path (Masc.Fusion_config_edit.Set_settings { Fusion_config_writer.enabled = false })
        with
        | Ok _ -> ()
        | Error error ->
          failf "turning Fusion off: %s" (Masc.Fusion_config_edit.error_message error));
       check bool "Fusion is off in the file" true
         (contains (read path) "[fusion]\nenabled = false\n");
       check (list (pair string bool)) "nobody calls it any more" [ "keyless", false ] (called ()))
;;

(* A run trims a seat before it resolves it, so a padded seat names the route
   too: the rename rewrites it and the remove refuses on it. The refusal is
   the server's own sentence, pinned here word for word. *)
let test_a_padded_seat_names_the_route route () =
  with_config ~more:route.tables (fun path ->
    let padded = " " ^ route.id ^ " " in
    let trio = { (preset_named path "trio") with Fusion_policy.judge = padded } in
    (match apply path (Masc.Fusion_config_edit.Upsert_preset trio) with
     | Ok _ -> ()
     | Error error -> failf "seating trio: %s" (Masc.Fusion_config_edit.error_message error));
    check string "the padded seat is on disk" padded (preset_named path "trio").judge;
    (match route.remove ~path route.id with
     | Ok () -> failf "the %s a padded seat names was removed" route.kind
     | Error detail ->
       check string "the server's refusal"
         (Printf.sprintf "%s %S is in use by [fusion.presets.trio].judge" route.kind route.id)
         detail);
    (match route.rename ~path route.id ~new_id:"arbiter" with
     | Ok () -> ()
     | Error detail -> failf "rename refused: %s" detail);
    check string "the padded seat took the new name" "arbiter" (preset_named path "trio").judge)
;;

(* A preset the Fusion writer cannot address -- here, inline [judges] --
   refuses the rename, and the refusal says the rename reached it. *)
let test_an_unaddressable_seat_refuses_the_rename route () =
  with_config ~more:route.tables (fun path ->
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
      ^ Printf.sprintf "judges = [ { model = %S, system_prompt = \"First.\" } ]\n" route.id
      ^ String.sub text (at + String.length marker)
          (String.length text - at - String.length marker)
    in
    write_file path seated;
    check string "the inline seat loads" route.id
      (match (preset_named path "trio").judges with
       | [ judge ] -> judge.jmodel
       | _ -> fail "trio must read one inline first judge");
    (match route.rename ~path route.id ~new_id:"arbiter" with
     | Ok () -> fail "a rename rewrote a preset the writer cannot address"
     | Error detail ->
       check bool "the refusal says the rename reached the preset" true
         (contains detail (Printf.sprintf "%S rewrites a seat of preset trio" route.id)));
    check string "file untouched" seated (read path))
;;

(* For each kind of seat alone, the lane references and the Fusion route check
   both see it: the lane check reports that seat, and the Fusion check refuses
   the same route while no lane or runtime declares it. *)
let test_fusion_and_lane_checks_see_the_same_seats () =
  with_config (fun path ->
    let config =
      match Runtime_toml.parse_string (read path) with
      | Ok config -> config
      | Error _ -> fail "fixture must parse"
    in
    List.iter
      (fun (seat, panel, judge, judges) ->
         let label = Fusion_policy.seat_kind_key seat in
         let probe =
           seats_on ~route:"ghost" ~panel ~judge ~judges (preset_named path "trio")
         in
         let validated =
           match Fusion_policy.Validated_preset.of_preset probe with
           | Ok validated -> validated
           | Error _ -> failf "%s probe must validate" label
         in
         (* The lane writers read the seats from the text, so the probe is
            written the way the Fusion writer would write it and read back. *)
         let seats =
           match Fusion_config_writer.upsert_preset (read path) validated with
           | Error error ->
             failf "%s probe must write: %s" label (Fusion_config_writer.error_message error)
           | Ok text ->
             (match Fusion_config.seat_routes_of_toml (Otoml.Parser.from_string text) with
              | Ok seats -> seats
              | Error error ->
                failf "%s probe seats: %s" label (Fusion_config.config_error_message error))
         in
         let on_ghost =
           List.filter_map
             (fun (reference, route) ->
                if String.equal route "ghost" then Some reference else None)
             (Runtime_config_text.route_references config seats)
         in
         check bool (label ^ ": the lane check reports the seat") true
           (on_ghost = [ Runtime_config_text.Fusion_seat { preset = "trio"; seat } ]);
         match apply path (Masc.Fusion_config_edit.Upsert_preset probe) with
         | Error (Masc.Fusion_config_edit.Route_unresolved { route = "ghost"; _ }) -> ()
         | Error error ->
           failf "%s: unexpected refusal %s" label (Masc.Fusion_config_edit.error_message error)
         | Ok _ -> failf "%s: the Fusion check saved a seat on an unknown route" label)
      [ Fusion_policy.Panel_member, true, false, false
      ; Fusion_policy.Judge, false, true, false
      ; Fusion_policy.First_judge, false, false, true
      ])
;;

let test_operation_json_is_strict () =
  let refuses label json =
    match Masc.Fusion_config_edit.operation_of_yojson json with
    | Error _ -> ()
    | Ok _ -> failf "%s must be refused" label
  in
  refuses "unknown kind" (`Assoc [ "kind", `String "drop_everything" ]);
  refuses "unknown key" (`Assoc [ "kind", `String "delete_preset"; "name", `String "a"; "force", `Bool true ]);
  refuses "missing key" (`Assoc [ "kind", `String "rename_preset"; "from", `String "a" ]);
  refuses "wrong type"
    (`Assoc
       [ "kind", `String "set_settings"
       ; "enabled", `String "true"
       ]);
  match
    Masc.Fusion_config_edit.operation_of_yojson
      (`Assoc [ "kind", `String "rename_preset"; "from", `String "a"; "to", `String "b" ])
  with
  | Ok (Masc.Fusion_config_edit.Rename_preset { from = "a"; target = "b" }) -> ()
  | Ok _ | Error _ -> fail "a well-formed rename decodes"
;;

(* What holds of a route for as long as a seat names it. *)
let seated route =
  let case name test = test_case name `Quick (test route) in
  ( "seats on the " ^ route.kind
  , [ case "a rename carries assignments, default and Fusion seats together"
        test_a_rename_rewrites_fusion_seats
    ; case "a removal is refused while a seat names it"
        test_a_removal_is_refused_while_a_seat_names_it
    ; case "a padded seat names the route" test_a_padded_seat_names_the_route
    ; case "an unaddressable seat refuses the rename"
        test_an_unaddressable_seat_refuses_the_rename
    ; case "an invalid preset elsewhere does not hide the seats"
        test_an_invalid_preset_elsewhere_does_not_hide_the_seats
    ; case "edits refuse while the seats cannot be read"
        test_edits_refuse_while_the_seats_cannot_be_read
    ] )
;;

let () =
  run
    "fusion config edit"
    [ ( "apply"
      , [ test_case "upsert writes an order judge" `Quick test_upsert_writes_an_order_judge
        ; test_case "unchanged upsert leaves the file" `Quick
            test_unchanged_upsert_leaves_the_file
        ; test_case "stale revision is refused" `Quick test_stale_revision_is_refused
        ; test_case "unknown route is refused" `Quick test_unknown_route_is_refused
        ; test_case "invalid preset is refused" `Quick test_invalid_preset_is_refused
        ; test_case "rename keeps the preset" `Quick test_rename_keeps_the_preset
        ] )
    ; seated an_order
    ; seated a_lane
    ; ( "seats"
      , [ test_case "a raw save is refused while a seat names the removed order" `Quick
            test_a_raw_save_is_refused_while_a_seat_names_the_removed_order
        ; test_case "a seat already broken on disk does not block other saves" `Quick
            test_a_seat_already_broken_on_disk_does_not_block_other_saves
        ; test_case "Fusion turns off with a seat on an account without its key" `Quick
            test_fusion_turns_off_with_a_seat_on_an_account_without_its_key
        ; test_case "the Fusion and lane checks see the same seats" `Quick
            test_fusion_and_lane_checks_see_the_same_seats
        ] )
    ; ( "json", [ test_case "operation JSON is strict" `Quick test_operation_json_is_strict ] )
    ]
;;
