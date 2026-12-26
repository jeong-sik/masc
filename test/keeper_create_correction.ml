open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store

module Patch = Server_dashboard_http_candle_config

let now = Clock.Mono.of_ns 1_000_000_000L
let decode = function Ok value -> value | Error message -> Alcotest.fail message

let key ?(ctrl = false) input m =
  let event : Keymap.Input.key_event =
    { key = input; mods = { ctrl; alt = false; shift = false } }
  in
  Update.step ~now m (Msg.Key_event event)

let press input m = fst (key input m)
let enter = press Keymap.Input.Enter

let type_text text m =
  String.fold_left (fun m c -> press (Keymap.Input.Char (String.make 1 c)) m) m text

let receive reply (m : Model.t) =
  fst (Update.step ~now m (Msg.Http_reply { epoch = m.epoch; reply }))

let new_keeper ~base_path ~name =
  let m = Model.initial ~auth_session:Rbac.admin_session ~cols:144 ~rows:40 () in
  let m, cmds = key (Char "n") { m with nav = { m.nav with workspace = Nav.Keepers } } in
  let target = Wire_config.Target_keeper_create in
  Alcotest.(check bool) "creation asks for the new Keeper schema" true
    (Cmd.reads (Cmd.Get_config_schema target) cmds);
  match Patch.config_schema_json ~base_path ~target:Target_keeper_create () with
  | Error _ -> Alcotest.fail "cannot read the creation schema"
  | Ok json ->
    let schema, meta = decode (Wire_config.decode_config_schema_with_meta json) in
    m
    |> receive (Reply_config_schema { target; meta; result = Ok schema })
    |> type_text name
    |> enter

let send ~config ~caller ~dry_run m =
  let pending, commands =
    if dry_run then key (Char "d") m else key ~ctrl:true (Char "s") m
  in
  let submission =
    match List.filter_map
            (function
              | Cmd.Http_post { req = Cmd.Post_config_patch req; _ } -> Some req
              | _ -> None)
            commands with
    | [ req ] -> req
    | _ -> Alcotest.fail "expected one settings request"
  in
  let body_str =
    Cmd.post_request_body (Cmd.Post_config_patch submission) |> Yojson.Safe.to_string
  in
  let result =
    match Patch.config_patch_json ~config ~actor:"tui-test" ~caller ~body_str () with
    | Ok json ->
      let response = decode (Wire_config.decode_patch_response json) in
      Alcotest.(check bool) "the server used the chosen mode" dry_run response.dry_run;
      Alcotest.(check bool) "only saving applies the edits" (not dry_run) response.applied;
      Ok response
    | Error (status, json) ->
      let status = Httpun.Status.to_code status in
      Alcotest.(check int) "the incomplete draft is refused" 422 status;
      let api_error = Some (decode (Wire_common.decode_api_error json)) in
      Error (Msg.Http_error { status; body = Yojson.Safe.to_string json; api_error })
  in
  pending, Msg.Reply_config_patch { submission; result }

let check_focus tab full_key (m : Model.t) =
  Alcotest.(check bool) "the right settings tab is open" true
    (m.nav.overlay = Some (Nav.Settings tab) && Nav.equal_settings_tab tab m.config.active_tab);
  Alcotest.(check bool) "Enter can edit the field" true
    (Config_store.equal_settings_pane Pane_inspector m.config.settings_pane);
  Alcotest.(check (option string)) "the field that prevented creation is selected"
    (Some full_key)
    (Option.map (fun (f : Wire_config.schema_field) -> f.full_key)
       (Config_store.selected_field m.config))

let run ~config ~base_path ~caller ~name ~instructions ~check_unwritten =
  let send = send ~config ~caller in
  let submit ~dry_run m =
    let pending, reply = send ~dry_run m in
    receive reply pending
  in
  let draft = new_keeper ~base_path ~name in
  let pending, refusal = send ~dry_run:true draft in
  let renaming = pending |> press (Char "n") |> type_text "b" in
  let typing = receive refusal renaming in
  Alcotest.(check bool) "the refusal leaves the name editor open" true
    (Config_store.is_editing_new_keeper_name typing.config);
  Alcotest.(check string) "typing survives the refusal" (name ^ "b")
    (enter typing).config.new_keeper_name;
  let hidden = receive refusal { pending with nav = { pending.nav with overlay = None } } in
  Alcotest.(check bool) "a closed form stays closed" true (Option.is_none hidden.nav.overlay);
  let role = receive refusal pending in
  check_focus Settings_keepers_companies "keeper.instructions" role;
  let edited = role |> enter |> type_text instructions |> enter in
  let pending, refusal = send ~dry_run:false edited in
  let unrelated =
    match refusal with
    | Reply_config_patch
        { submission; result = Error (Http_error ({ api_error = Some api; _ } as response)) } ->
      let api_error = Some { api with code = Wire_common.Store_unavailable } in
      let result = Error (Msg.Http_error { response with api_error }) in
      receive (Reply_config_patch { submission; result }) pending
    | _ -> Alcotest.fail "expected a field refusal"
  in
  Alcotest.(check bool) "a store error with a field cannot move focus" true
    (Nav.equal_settings_tab unrelated.config.active_tab Settings_keepers_companies);
  let searching = pending |> press (Char "/") |> type_text "keeper" in
  let uninterrupted = receive refusal searching in
  Alcotest.(check bool) "the operator keeps the search on the same tab" true
    (uninterrupted.nav.filter_focused &&
     Nav.equal_settings_tab uninterrupted.config.active_tab Settings_keepers_companies);
  let revised =
    Config_store.stage_patch ~full_key:"keeper.instructions"
      (Set_scalar { table = "keeper"; key = "instructions"; value = "Review the diff" })
      pending.config
  in
  let delayed = receive refusal { pending with config = revised } in
  Alcotest.(check bool) "an older save cannot redirect the revised draft" true
    (Nav.equal_settings_tab delayed.config.active_tab Settings_keepers_companies);
  Alcotest.(check bool) "an old refusal does not label revised fields invalid" true
    (delayed.config.save_state = Save_idle);
  let edited_after_failure =
    Config_store.stage_patch ~full_key:"keeper.instructions"
      (Set_scalar { table = "keeper"; key = "instructions"; value = "Another role" })
      unrelated.config
  in
  Alcotest.(check bool) "editing does not settle a store error" true
    (match edited_after_failure.save_state with Save_failed _ -> true | _ -> false);
  let profile = receive refusal pending in
  check_focus Settings_sandbox_ssh "keeper.sandbox_profile" profile;
  Alcotest.(check bool) "the current form carries the refused field" true
    (match profile.config.save_state with
     | Save_failed { invalid_field = Some "keeper.sandbox_profile"; _ } -> true
     | _ -> false);
  let image = profile |> enter |> submit ~dry_run:true in
  check_focus Settings_sandbox_ssh "keeper.sandbox_image" image;
  let reviewed = image |> enter |> submit ~dry_run:true in
  Alcotest.(check bool) "the complete draft previews" true
    (match reviewed.config.dry_run_preview with Dry_run_ready _ -> true | _ -> false);
  Alcotest.(check bool) "the corrected draft no longer carries the refusal" true
    (reviewed.config.save_state = Save_idle);
  check_unwritten ();
  let saved = submit ~dry_run:false reviewed in
  Alcotest.(check bool) "the submitted draft was saved" true
    (match saved.config.save_state with Save_succeeded _ -> true | _ -> false);
  Alcotest.(check int) "the saved edits have settled" 0 (Config_store.dirty_count saved.config)
