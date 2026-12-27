open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Test_store_fixture

let first = board_post "inventory"
let second = board_post "packing"
let note : Wire_board.board_comment =
  { id = "reply"; parent_id = None; author = "counter"; body = "Twelve boxes";
    score = 0; author_karma = Observed.unreported; audience_label = None;
    attachments = []; created_at_unix = 104. }

let board () =
  let m = Model.initial ~auth_session:Rbac.worker_session ~cols:140 ~rows:40 () in
  let feed = { Wire_board.posts = [first; second]; has_more = false; unreadable_sources = [] } in
  let knowledge =
    m.knowledge |> Knowledge_store.set_tab Nav.Knowledge_board
    |> Knowledge_board_store.apply_board ~observed_at:t0 feed
    |> Knowledge_board_store.apply_thread ~observed_at:t1 (first, [note])
  in
  { m with knowledge; nav = { m.nav with workspace = Nav.Knowledge;
                                       sidebar_focused = false; pane_index = 1 } }

let press input m = Update.step ~now:t2 m (Msg.Key_event input)
let type_char c m = fst (press (char_key c) m)
let number = char_key "#"
let copy_field = char_key ~ctrl:true "y"

let copy expected input (m : Model.t) =
  let next, commands = press input m in
  let texts = List.filter_map (function Cmd.Copy_clipboard s -> Some s | _ -> None) commands in
  Alcotest.(check (list string)) "clipboard payloads" expected texts;
  Alcotest.(check bool) "copy never submits" false
    (List.exists (function Cmd.Http_post _ -> true | _ -> false) commands);
  next

let test_post_number () =
  let m = board () in
  ignore (copy [first.body] (char_key "y") m);
  let comments = type_char "v" m in
  ignore (copy [note.body] (char_key "y") comments);
  ignore (copy [first.id] number comments);
  ignore (copy [first.id] number { m with auth_session = Rbac.player_session });
  let selected = { m with nav = { m.nav with pane_index = 0 } }
                 |> press (key Keymap.Input.Down) |> fst in
  ignore (copy [second.id] number selected);
  ignore (copy [] number { m with nav = { m.nav with sidebar_open = Some true;
                                                       sidebar_focused = true } });
  let typing = copy [] number (type_char "/" m) in
  Alcotest.(check string) "the filter accepts punctuation" "#" typing.knowledge.filter_query;
  let wiki = m |> type_char "]" |> type_char "/" in
  let filtered = String.fold_left (fun m c -> type_char (String.make 1 c) m) wiki second.id in
  let back = filtered |> press (key Keymap.Input.Enter) |> fst |> type_char "[" in
  ignore (copy [second.id] number back);
  let other = board_post "external" in
  let waiting, _ = Nav_jump.jump_to_knowledge_thread m other.id in
  ignore (copy [] number waiting);
  let reply = Msg.Reply_board_thread { post_id = other.id; result = Ok (other, []) } in
  let opened, _ =
    Update.step ~now:t2 waiting (Msg.Http_reply { epoch = waiting.epoch; reply })
  in
  ignore (copy [other.id] number opened)

let test_copy_draft () =
  let m = board () in
  let editor =
    Nav.Board_author_form { post_id = first.id; node_id = "node-inventory"; revision = "prior";
      action = Nav.Edit_board_post { title = "Tally"; body = "  west\n  east\n" } }
  in
  let open_form kind = fst (Nav_forms.open_inline_modal m kind) in
  let edit = copy [] number (open_form editor) in
  let next = copy ["Tally#"] copy_field edit in
  let body = fst (press (key Keymap.Input.Tab) next) in
  let refused = fst (press (key Keymap.Input.Enter) body) in
  let copied = copy ["  west\n  east\n"] copy_field refused in
  (match refused.inline_modal, copied.inline_modal with
   | Some before, Some after when Option.is_some before.error ->
       Alcotest.(check string) "keep the same field" (Modal_form.modal_active_field_value before)
         (Modal_form.modal_active_field_value after);
       Alcotest.(check (option string)) "keep the refusal" before.error after.error
   | _ -> Alcotest.fail "copying must leave the refused draft in place");
  let writing = open_form Nav.Board_new_post in
  ignore (copy [] copy_field writing);
  ignore (copy ["y"] copy_field (type_char "y" writing));
  let replying = open_form (Nav.Board_comment { post_id = first.id; parent_id = None }) in
  ignore (copy ["#"] copy_field (type_char "#" replying));
  let closing =
    open_form (Nav.Board_author_form { post_id = first.id; node_id = "node-inventory";
                                       revision = "opened"; action = Nav.Close_board_post })
    |> type_char "x" |> press (key Keymap.Input.Tab) |> fst
  in
  let with_successor = fst (Update.step ~now:t2 closing (Msg.Paste_text second.id)) in
  ignore (copy [second.id] copy_field with_successor);
  let admin = { m with auth_session = Rbac.admin_session } in
  let private_form, _ = Nav_forms.open_inline_modal admin (Nav.Github_token_form "local") in
  let unrelated = type_char "x" private_form in
  (match unrelated.inline_modal with
   | Some modal ->
       (match List.nth_opt modal.fields modal.active_field with
        | Some field when field.secret && String.equal field.value "x" -> ()
        | None | Some _ -> Alcotest.fail "expected active masked input")
   | None -> Alcotest.fail "expected an editable account form");
  ignore (copy [] copy_field unrelated);
  let hostname = fst (press (key Keymap.Input.Tab) unrelated) in
  ignore (copy [] copy_field hostname)

let suites =
  [ "board_copy",
    [ Alcotest.test_case "distinguish post, comment and jump" `Quick test_post_number
    ; Alcotest.test_case "copy only the board draft field being edited" `Quick test_copy_draft ] ]
