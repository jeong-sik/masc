open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Test_store_fixture

module D = Wire_board.Direct

let step msg m = Update.step ~now:t2 m msg
let press k = step (Msg.Key_event k)
let type_key k m = fst (press k m)
let ctrl = char_key ~ctrl:true
let enter = key Keymap.Input.Enter
let escape = key Keymap.Input.Escape
let tab = key Keymap.Input.Tab
let paste text m = fst (step (Msg.Paste_text text) m)
let reply message (m : Model.t) =
  step (Msg.Http_reply { epoch = m.epoch; reply = message }) m

let workspace () =
  let m = Model.initial ~auth_session:Rbac.worker_session ~cols:120 ~rows:30 () in
  let knowledge = Knowledge_store.set_tab Nav.Knowledge_board m.knowledge in
  { m with knowledge; nav = { m.nav with workspace = Nav.Knowledge; sidebar_focused = false } }

let title = "Count for @alice"
let body = "@bob check the inventory"

let start m =
  fst (Nav_forms.open_inline_modal m Nav.Board_new_post)
  |> type_key (ctrl "d") |> paste title |> type_key tab |> paste body

let no_write why k m =
  let next, commands = press k m in
  Alcotest.(check bool) why false
    (List.exists (function Cmd.Http_post _ -> true | _ -> false) commands);
  next

let request k m =
  match press k m with
  | next, [Cmd.Http_post { req = (Cmd.Post_board_direct
      { modal_submission_id; request } as req); _ }] ->
      Alcotest.(check string) "no draft in path" "/graphql" (Cmd.post_request_path req);
      let variables = Yojson.Safe.Util.member "variables" (Cmd.post_request_body req) in
      next, modal_submission_id, request, variables
  | _ -> Alcotest.fail "expected a single Direct request"

let preview m =
  let pending, ticket, action, vars = request enter m in
  match action with
  | D.Publish _ | D.Recover _ -> Alcotest.fail "Enter must only preview readers"
  | D.Preview draft ->
      let open Yojson.Safe.Util in
      Alcotest.(check string) "preview title" draft.title (vars |> member "title" |> to_string);
      Alcotest.(check string) "preview body" draft.body (vars |> member "body" |> to_string);
      pending, ticket, draft

let readers draft names =
  let data = `Assoc ["boardDirectRecipients", `Assoc [
    "__typename", `String "BoardAudienceTargets";
    "targets", `List (List.map (fun name -> `String name) names) ]] in
  D.decode_preview draft (`Assoc ["data", data])

let answer ticket result m =
  fst (reply (Msg.Reply_board_recipients { modal_submission_id = ticket; result }) m)

let reviewed ?(names = ["alice"; "bob"]) m =
  let pending, ticket, draft = preview m in
  match readers draft names with
  | Ok result -> answer ticket (Ok result) pending
  | Error detail -> Alcotest.fail detail

let submission_id fields =
  let open Yojson.Safe.Util in
  fields |> member "submission" |> member "id" |> to_string

let input_for ~mode (submission : D.submission) variables =
  let open Yojson.Safe.Util in
  let input = member "input" variables in
  Alcotest.(check string) "submission id on the wire" submission.id (submission_id input);
  Alcotest.(check string) "Direct action on the wire" mode
    (input |> member "submission" |> member "mode" |> to_string);
  input

let send m =
  let pending, ticket, action, variables = request (ctrl "p") m in
  match action with
  | D.Preview _ | D.Recover _ -> Alcotest.fail "confirmation did not publish"
  | D.Publish submission -> pending, ticket, input_for ~mode:"PUBLISH" submission variables

let receipt ticket result m =
  let next, commands =
    reply (Msg.Reply_board_direct { modal_submission_id = ticket; result }) m
  in
  Alcotest.(check bool) "no automatic submission on a reply" false
    (List.exists (function Cmd.Http_post _ -> true | _ -> false) commands);
  next, commands

let test_confirm () =
  let initial = start (workspace ()) in
  let draft = no_write "no readers yet" (ctrl "p") initial in
  let ready = reviewed draft |> no_write "repeated Enter" enter in
  let editing = type_key escape ready |> paste " again" in
  let revised = no_write "old confirmation spent" (ctrl "p") editing in
  let pending, ticket, fields = reviewed revised |> send in
  let open Yojson.Safe.Util in
  Alcotest.(check string) "title" title (fields |> member "title" |> to_string);
  Alcotest.(check string) "edited body" (body ^ " again") (fields |> member "body" |> to_string);
  Alcotest.(check (list string)) "checked names" ["alice"; "bob"]
    (fields |> member "confirmedTargets" |> to_list |> List.map to_string);
  let once = no_write "do not send twice" (ctrl "p") pending in
  let next, _ = receipt ticket (Ok (D.Created "p-stock")) once in
  Alcotest.(check bool) "saved post closes its draft" true (Option.is_none next.inline_modal);
  let _, _, another = start next |> paste " again" |> reviewed |> send in
  Alcotest.(check bool) "deliberately sending the same post again uses a new id" false
    (String.equal (submission_id fields) (submission_id another))

let test_refused () =
  let original = start (workspace ()) |> reviewed in
  let pending, ticket, fields = send original in
  List.iter (fun result ->
    let next, commands = receipt ticket result pending in
    Alcotest.(check bool) "no read after a proven refusal" false
      (List.exists (function Cmd.Http_get { req = Cmd.Get_board_feed _; _ } -> true
                   | _ -> false) commands);
    let held = no_write "confirm again before retry" (ctrl "p") next in
    let _, _, revised = paste " again" held |> reviewed |> send in
    Alcotest.(check string) "retained the editable body" (body ^ " again")
      Yojson.Safe.Util.(member "body" revised |> to_string);
    Alcotest.(check bool) "a new submission for the edit" false
      (String.equal (submission_id fields) (submission_id revised)))
    [ Ok (D.Refused "readers changed")
    ; Error (Msg.Http_error { status = 403; body = ""; api_error = None })
    ; Error (Msg.Transport Health.Connect_refused) ]

let test_late () =
  let pending, first, draft = start (workspace ()) |> preview in
  List.iter (fun names ->
      Alcotest.(check bool) "invalid audience cannot be confirmed" true
        (Result.is_error (readers draft names))) [ []; ["bob"; " "] ];
  let other, second, _ = pending |> type_key escape |> start |> preview in
  let late = answer first (Ok (D.Unavailable "from the closed form")) other in
  (match late.inline_modal with
   | Some { submitting = true; submission_id; error = None; _ } ->
       Alcotest.(check int) "other request still waiting" second submission_id
   | Some _ | None -> Alcotest.fail "late answer changed the new request");
  let refused = answer second (Ok (D.Unavailable "unknown")) late in
  let draft = no_write "unresolved readers" (ctrl "p") refused in
  let ready = reviewed draft in
  let identity : Wire_common.auth_whoami =
    { principal = { kind = Rbac.Human; id = "other" }; role = Rbac.Admin;
      binding = { kind = Rbac.Session; id = "new-session" } }
  in
  let switched, _ = reply (Msg.Reply_auth_whoami (Ok identity)) ready in
  Alcotest.(check bool) "no preview for a new identity" true (Option.is_none switched.inline_modal)

let test_all_readers () =
  let names = List.init 48 (fun index -> Printf.sprintf "counter-%d" index) in
  let ready = start (workspace ()) |> reviewed ~names in
  let moved = type_key (key Keymap.Input.Page_down) ready in
  Alcotest.(check bool) "can reach recipients off the first page" true
    (moved.nav.dialog_scroll_offset > ready.nav.dialog_scroll_offset);
  let _, _, input = send moved in
  let open Yojson.Safe.Util in
  Alcotest.(check (list string)) "keeps every confirmed target" names
    (input |> member "confirmedTargets" |> to_list |> List.map to_string)

let personal_keepers () =
  Model.initial ~auth_session:Rbac.worker_session ~cols:120 ~rows:30 ()
  |> type_key (char_key "@") |> type_key (char_key "p")

let keeper_list rows m = fst (reply (Msg.Reply_auth_keepers (Ok rows)) m)

let east : Wire_personal_keepers.personal_keeper =
  { keeper_id = "counter"; engine_name = "kp-east"; runtime_id = None }

let test_personal_address () =
  let west : Wire_personal_keepers.personal_keeper =
    { keeper_id = "stock"; engine_name = "kp-west"; runtime_id = Some "warehouse" }
  in
  let m = personal_keepers () |> keeper_list [west; east] |> type_key (char_key "j") in
  let draft =
    no_write "open without sending a chat or post" (char_key "B") m
    |> paste "Recount" |> type_key tab |> paste "How many boxes?"
    |> keeper_list [west] |> no_write "review before publication" (ctrl "p")
  in
  let ready = reviewed ~names:[east.engine_name] draft in
  let _, _, fields = send ready in
  let open Yojson.Safe.Util in
  Alcotest.(check string) "kept the title" "Recount" (fields |> member "title" |> to_string);
  Alcotest.(check string) "the address is part of the checked body"
    "@kp-east\nHow many boxes?" (fields |> member "body" |> to_string);
  Alcotest.(check (list string)) "neither the visible name nor the new selection"
    [east.engine_name] (fields |> member "confirmedTargets" |> to_list |> List.map to_string)

let test_personal_refusal () =
  let cannot_open reason model =
    let next = no_write reason (char_key "B") model in
    Alcotest.(check bool) reason true (Option.is_none next.inline_modal)
  in
  let empty = personal_keepers () in
  cannot_open "no Keeper" (keeper_list [] empty);
  List.iter (fun engine_name ->
    cannot_open "never substitute the display name or add an extra address"
      (keeper_list [{ east with engine_name }] empty))
    [""; "kp-east @elsewhere"; "@all"];
  let selected = keeper_list [east] empty in
  cannot_open "a service cannot use a person's selection"
    { selected with auth_session = Rbac.service_worker };
  cannot_open "a player cannot compose" { selected with auth_session = Rbac.player_session }

let suites =
  let quick name = Alcotest.test_case name `Quick in
  [ "board_direct",
    [ quick "confirm the draft once and invalidate on edit" test_confirm
    ; quick "keep text editable after a refused publication" test_refused
    ; quick "reject empty, late and previous-session replies" test_late
    ; quick "scroll and send the full list of recipients" test_all_readers
    ; quick "choose a Keeper without a runtime before the list changes" test_personal_address
    ; quick "no personal draft without an address and account access" test_personal_refusal ] ]
