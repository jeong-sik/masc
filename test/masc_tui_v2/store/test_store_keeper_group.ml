open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Test_store_fixture

let step msg m = fst (Update.step ~now:t0 m msg)
let press k = step (Msg.Key_event k)
let paste text = step (Msg.Paste_text text)
let tab = press (key Keymap.Input.Tab)
let enter m = Update.step ~now:t1 m (Msg.Key_event (key Keymap.Input.Enter))

let palette query m =
  let next = m |> press (char_key ~ctrl:true "k") |> paste query in
  let index =
    Palette_search.palette_entries next
    |> List.find_index (fun (e : Palette_search.palette_entry) ->
           match e.action with
           | Palette_search.Pal_create_keeper_group -> true
           | _ -> false)
  in
  next, index

let open_form m =
  match palette "새 Keeper 그룹" m with
  | _, None -> Alcotest.fail "missing group command in the empty fleet"
  | menu, Some selected ->
      let next, commands = enter { menu with palette = { menu.palette with selected } } in
      (match next.nav.overlay, next.inline_modal, commands with
       | Some (Nav.Inline_action Nav.Keeper_group_create_form), Some _, [] -> next
       | _ -> Alcotest.fail "selecting the command must open an empty form")

let submit m =
  match enter m with
  | pending, [ Cmd.Http_post
      { req = (Cmd.Post_keeper_group_create { modal_submission_id; group } as req);
        epoch } ] ->
      Alcotest.(check string) "mutation endpoint" "/graphql" (Cmd.post_request_path req);
      let deliver result m =
        let reply =
          Msg.Reply_keeper_group_create { modal_submission_id; group_id = group.id; result }
        in
        Update.step ~now:t2 m (Msg.Http_reply { epoch; reply })
      in
      pending, modal_submission_id, group, deliver
  | _ -> Alcotest.fail "expected one group creation request"

let initial auth_session = Model.initial ~auth_session ~cols:140 ~rows:40 ()

let test_discovery () =
  List.iter
    (fun (session, visible) ->
      let _, index = palette "create keeper group" (initial session) in
      Alcotest.(check bool) "session may discover group creation" visible (Option.is_some index))
    [ Rbac.admin_session, true; Rbac.worker_session, false; Rbac.admin_pat, false ];
  let opened = open_form (initial Rbac.admin_session) in
  let empty, cmds = enter (paste "  " opened) in
  Alcotest.(check bool) "missing ID stays editable and sends nothing" true
    (List.is_empty cmds &&
     match empty.inline_modal with
     | Some modal -> Option.is_some modal.error && Modal_form.is_editable empty modal
     | None -> false)

let test_retry () =
  let draft =
    initial Rbac.admin_session |> open_form |> paste " news-desk " |> tab |> tab
    |> paste "아침\n저녁" |> tab |> paste "  첫 줄" |> press (char_key ~ctrl:true "j")
    |> paste "다음 줄  " |> tab |> paste " goal-1 \n\ngoal-2"
  in
  let pending, first_id, group, deliver = submit draft in
  Alcotest.(check string) "trimmed ID" "news-desk" group.id;
  Alcotest.(check string) "blank name uses the ID" group.id group.name;
  Alcotest.(check string) "description" "아침\n저녁" group.description;
  Alcotest.(check string) "instruction spacing" "  첫 줄\n다음 줄  " group.instructions;
  Alcotest.(check (list string)) "one goal per line" [ "goal-1"; "goal-2" ] group.goals;
  let _, repeated = enter pending in
  Alcotest.(check bool) "no duplicate request" true (List.is_empty repeated);
  let refused = Ok (Wire_keeper_group.Refused "unknown goal") in
  let failure = Error (Msg.Transport Health.Stream_eof) in
  List.iter (fun result ->
      let next, _ = deliver result pending in
      Alcotest.(check bool) "retry keeps the draft editable with a reason" true
        (match next.inline_modal with
         | Some modal -> Modal_form.is_editable next modal && Option.is_some modal.error
         | None -> false);
      let retry, second_id, retried, _ = submit next in
      Alcotest.(check bool) "fresh submission of the same draft" true
        (not (Int.equal first_id second_id) && group = retried);
      List.iter (fun late ->
          let after, _ = deliver late retry in
          Alcotest.(check bool) "the earlier reply cannot unlock or close this form" true
            (after.inline_modal = retry.inline_modal))
        [ refused; failure; Ok Wire_keeper_group.Created ])
    [ refused; failure; Error (Msg.Decode_error "unexpected reply") ]

let test_membership_choices () =
  let base = initial Rbac.admin_session in
  let fleet = Fleet_roster.set_filter "existing" base.fleet in
  let previous, _, _, late = submit (open_form { base with fleet } |> paste "editors") in
  let next = previous |> press (key Keymap.Input.Escape) |> open_form in
  let pending, _, group, deliver = submit (next |> paste "local" |> tab |> paste "한글") in
  Alcotest.(check string) "explicit display name" "한글" group.name;
  let after_late, _ = late (Ok Wire_keeper_group.Created) pending in
  Alcotest.(check bool) "dismissed form cannot close the replacement" true
    (after_late.inline_modal = pending.inline_modal);
  List.iter (fun (target, refresh) ->
      let config = Config_store.set_target target after_late.config in
      let op = Wire_config.Set_scalar { table = "keeper"; key = "group"; value = "existing" } in
      let config = { config with dirty_fields = Config_store.String_map.singleton "keeper.group" op } in
      let saved, cmds = deliver (Ok Wire_keeper_group.Created) { after_late with config } in
      Alcotest.(check bool) "close this draft and keep the selected workspace and filter" true
        (Option.is_none saved.inline_modal && Option.is_none saved.nav.overlay
         && Nav.equal_workspace saved.nav.workspace base.nav.workspace
         && String.equal saved.fleet.filter_query fleet.filter_query);
      Alcotest.(check bool) "preserve unsaved settings" true
        (saved.config.dirty_fields = config.dirty_fields);
      let reread = List.exists (function
          | Cmd.Http_get { req = Cmd.Get_config_schema requested; _ } ->
              Config_store.equal_config_target requested target
          | _ -> false) cmds in
      Alcotest.(check bool) "refresh only Keeper membership choices" refresh reread)
    [ Wire_config.Target_keeper "alpha", true; Wire_config.Target_keeper_create, true;
      Wire_config.Target_runtime, false ]

let suites =
  [ "Keeper groups",
    [ Alcotest.test_case "discover and validate before POST" `Quick test_discovery;
      Alcotest.test_case "refusal, retry and late reply" `Quick test_retry;
      Alcotest.test_case "empty groups belong to Keeper settings" `Quick test_membership_choices ] ]
