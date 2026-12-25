(* The GTK window draws App_screen.t. Actions and network state stay in
   masc_desktop_session. Only the GTK domain calls this module. *)

open Masc_desktop_chat
open Masc_desktop_session

type t = {
  window : GWindow.window;
  notice : GMisc.label;
  login : GBin.alignment;
  connect_box : GPack.box;
  server_entry : GEdit.entry;
  connect_problem : GMisc.label;
  main : GPack.paned;
  connection_label : GMisc.label;
  keepers : GTree.list_store;
  name_column : string GTree.column;
  row_markup : string GTree.column;
  keeper_view : GTree.view;
  chat_title : GMisc.label;
  transcript : Window_transcript.t;
  empty : GMisc.label;
  earlier_button : GButton.button;
  chat_notice : GMisc.label;
  draft : GEdit.entry;
  send_button : GButton.button;
  mutable shown_rows : (string * string) list;
  mutable setting_draft : bool;
  mutable setting_selection : bool;
}

type action =
  | Connect_clicked of { server_text : string; credential : Masc_desktop_store.Settings.credential }
  | Refresh_clicked
  | Disconnect_clicked
  | Keeper_selected of string
  | Draft_changed of string
  | Send_clicked
  | Earlier_clicked

let visibility widget visible = if visible then widget#misc#show () else widget#misc#hide ()

let selected_row t =
  match t.keeper_view#selection#get_selected_rows with
  | path :: _ -> Some (t.keepers#get ~row:(t.keepers#get_iter path) ~column:t.name_column)
  | [] -> None

let create ~on_action =
  let provider = Window_style.create () in
  let style name widget = Window_style.apply provider name widget in
  let label ~class_name ~text ~packing =
    let label = GMisc.label ~text ~xalign:0. ~packing () in
    style class_name label;
    label
  in
  let button ~class_name ~text ~packing =
    let button = GButton.button ~label:text ~packing () in
    style class_name button;
    button
  in
  let window = GWindow.window ~title:"masc" ~width:960 ~height:640 () in
  style "masc-window" window;
  let outer = GPack.vbox ~packing:window#add () in
  let notice = label ~class_name:"masc-notice" ~text:"" ~packing:(outer#pack ~expand:false) in
  notice#set_line_wrap true;

  let login =
    GBin.alignment ~xalign:0.5 ~yalign:0.5 ~xscale:0. ~yscale:0. ~border_width:20
      ~packing:(outer#pack ~expand:true) ()
  in
  let login_card = GPack.vbox ~packing:login#add () in
  style "masc-login" login_card;
  let connect_box = GPack.vbox ~width:372 ~spacing:11 ~border_width:26 ~packing:login_card#add () in
  ignore (label ~class_name:"masc-muted" ~text:"MASC" ~packing:(connect_box#pack ~expand:false));
  ignore (label ~class_name:"masc-heading" ~text:"Keeper 서버에 연결" ~packing:(connect_box#pack ~expand:false));
  ignore (label ~class_name:"masc-field-label" ~text:"서버 주소" ~packing:(connect_box#pack ~expand:false));
  let server_entry = GEdit.entry ~packing:(connect_box#pack ~expand:false) () in
  style "masc-entry" server_entry;
  ignore (label ~class_name:"masc-field-label" ~text:"로그인 방식" ~packing:(connect_box#pack ~expand:false));
  let choices = GPack.vbox ~spacing:1 ~packing:(connect_box#pack ~expand:false) () in
  let workspace_choice =
    GButton.radio_button ~label:"이 컴퓨터의 masc 작업 폴더" ~active:true ~packing:(choices#pack ~expand:false) ()
  in
  let token_choice =
    GButton.radio_button ~group:workspace_choice#group ~label:"토큰" ~packing:(choices#pack ~expand:false) ()
  in
  style "masc-login-choice" workspace_choice;
  style "masc-login-choice" token_choice;
  let credential_entry = GEdit.entry ~packing:(connect_box#pack ~expand:false) () in
  style "masc-entry" credential_entry;
  let connect_problem = label ~class_name:"masc-notice" ~text:"" ~packing:(connect_box#pack ~expand:false) in
  connect_problem#set_line_wrap true;
  let connect_button = button ~class_name:"masc-primary" ~text:"연결" ~packing:(connect_box#pack ~expand:false) in

  let main = GPack.paned `HORIZONTAL ~packing:(outer#pack ~expand:true) () in
  let left = GPack.vbox ~width:240 () in
  main#pack1 ~resize:false ~shrink:false left#coerce;
  style "masc-sidebar" left;
  let sidebar_header = GPack.vbox ~spacing:18 ~border_width:18 ~packing:(left#pack ~expand:false) () in
  ignore (label ~class_name:"masc-brand" ~text:"MASC" ~packing:(sidebar_header#pack ~expand:false));
  ignore (label ~class_name:"masc-sidebar-label" ~text:"Keepers" ~packing:(sidebar_header#pack ~expand:false));
  let columns = new GTree.column_list in
  let name_column = columns#add Gobject.Data.string in
  let row_markup = columns#add Gobject.Data.string in
  let keepers = GTree.list_store columns in
  let keeper_scroll = GBin.scrolled_window ~hpolicy:`NEVER ~vpolicy:`AUTOMATIC ~packing:(left#pack ~expand:true) () in
  let keeper_view = GTree.view ~model:keepers ~packing:keeper_scroll#add () in
  style "masc-roster" keeper_view;
  keeper_view#set_headers_visible false;
  let text_renderer = GTree.cell_renderer_text [ `XPAD 18; `YPAD 11 ] in
  let ellipsize = { Gobject.name = "ellipsize"; conv = PangoEnums.Conv.ellipsize_mode } in
  Gobject.Property.set text_renderer#as_renderer ellipsize `END;
  let column = GTree.view_column ~renderer:(text_renderer, [ "markup", row_markup ]) () in
  ignore (keeper_view#append_column column);
  let left_footer = GPack.vbox ~border_width:14 ~spacing:10 ~packing:(left#pack ~expand:false) () in
  let connection_label =
    label ~class_name:"masc-sidebar-label" ~text:"" ~packing:(left_footer#pack ~expand:false)
  in
  connection_label#set_ellipsize `END;
  let left_buttons = GPack.hbox ~spacing:8 ~packing:(left_footer#pack ~expand:false) () in
  let refresh_button = button ~class_name:"masc-sidebar-button" ~text:"새로고침" ~packing:left_buttons#add in
  let disconnect_button = button ~class_name:"masc-sidebar-button" ~text:"연결 끊기" ~packing:left_buttons#add in

  let right = GPack.vbox () in
  main#pack2 ~resize:true ~shrink:false right#coerce;
  style "masc-chat" right;
  let header = GPack.hbox ~packing:(right#pack ~expand:false) () in
  style "masc-header" header;
  let header_row = GPack.hbox ~border_width:18 ~spacing:12 ~packing:(header#pack ~expand:true) () in
  let chat_title = label ~class_name:"masc-heading" ~text:"Keeper 대화" ~packing:(header_row#pack ~expand:true) in
  chat_title#set_ellipsize `END;
  let earlier_button = button ~class_name:"masc-secondary" ~text:"이전 기록" ~packing:(header_row#pack ~expand:false) in
  let empty = label ~class_name:"masc-muted" ~text:"왼쪽에서 대화할 Keeper를 선택하세요." ~packing:(right#pack ~expand:true) in
  empty#set_xalign 0.5;
  let transcript = Window_transcript.create provider ~packing:(right#pack ~expand:true) in
  let composer = GPack.vbox ~packing:(right#pack ~expand:false) () in
  style "masc-composer" composer;
  let composer_inner = GPack.vbox ~border_width:16 ~spacing:8 ~packing:composer#add () in
  let chat_notice = label ~class_name:"masc-notice" ~text:"" ~packing:(composer_inner#pack ~expand:false) in
  chat_notice#set_line_wrap true;
  let send_row = GPack.hbox ~spacing:10 ~packing:(composer_inner#pack ~expand:false) () in
  let draft = GEdit.entry ~packing:(send_row#pack ~expand:true) () in
  style "masc-entry" draft;
  draft#set_placeholder_text "메시지 쓰기";
  let send_button = button ~class_name:"masc-primary" ~text:"보내기" ~packing:(send_row#pack ~expand:false) in
  let t =
    { window; notice; login; connect_box; server_entry; connect_problem; main; connection_label; keepers; name_column;
      row_markup; keeper_view; chat_title; transcript; empty; earlier_button; chat_notice; draft; send_button;
      shown_rows = []; setting_draft = false; setting_selection = false }
  in
  (* Changing sign-in mode clears the field before it can reveal a token. *)
  let set_credential_mode () =
    credential_entry#set_text "";
    credential_entry#set_visibility workspace_choice#active;
    credential_entry#set_placeholder_text
      (if workspace_choice#active then "작업 폴더의 절대 경로" else "접근 토큰")
  in
  set_credential_mode ();
  let connect () =
    let value = credential_entry#text in
    let credential : Masc_desktop_store.Settings.credential =
      if workspace_choice#active then Workspace value else Token value
    in
    on_action (Connect_clicked { server_text = server_entry#text; credential });
    match credential with Workspace _ -> () | Token _ -> credential_entry#set_text ""
  in
  ignore (workspace_choice#connect#toggled ~callback:set_credential_mode);
  ignore (connect_button#connect#clicked ~callback:connect);
  ignore (credential_entry#connect#activate ~callback:connect);
  ignore (refresh_button#connect#clicked ~callback:(fun () -> on_action Refresh_clicked));
  ignore (disconnect_button#connect#clicked ~callback:(fun () -> on_action Disconnect_clicked));
  ignore
    (keeper_view#selection#connect#changed ~callback:(fun () ->
         if not t.setting_selection then Option.iter (fun name -> on_action (Keeper_selected name)) (selected_row t)));
  ignore (draft#connect#changed ~callback:(fun () -> if not t.setting_draft then on_action (Draft_changed draft#text)));
  ignore (send_button#connect#clicked ~callback:(fun () -> on_action Send_clicked));
  ignore (draft#connect#activate ~callback:(fun () -> on_action Send_clicked));
  ignore (earlier_button#connect#clicked ~callback:(fun () -> on_action Earlier_clicked));
  t

let set_label (label : GMisc.label) value =
  label#set_text (Option.value value ~default:"");
  visibility label (Option.is_some value)

let roster_markup name status =
  let status, color =
    match status with
    | "active" -> "활성", "#92e5c4"
    | "paused" -> "일시정지", "#f0c88d"
    | _ -> status, "#b9c6dc"
  in
  Printf.sprintf "<span foreground=\"#ffffff\" weight=\"semibold\">%s</span>\n<span size=\"small\" foreground=\"%s\">%s</span>"
    (Glib.Markup.escape_text name) color (Glib.Markup.escape_text status)

let draw_roster t app =
  let rows =
    match App_screen.roster app with
    | Some (Ok roster) ->
      List.map (fun (row : Keeper_chat_wire_t.keeper_roster_row) -> row.name, row.status) roster.rows
      @ List.map (fun (row : Keeper_chat_wire_t.keeper_roster_unreadable_row) ->
          row.name, "설정 오류 · " ^ row.effective_meta_error.message) roster.unreadable
    | Some (Error _) | None -> []
  in
  t.setting_selection <- true;
  if rows <> t.shown_rows then begin
    if List.map fst rows = List.map fst t.shown_rows then
      List.iteri
        (fun index (name, status) ->
          let row = t.keepers#get_iter (GTree.Path.create [ index ]) in
          t.keepers#set ~row ~column:t.row_markup (roster_markup name status))
        rows
    else begin
      t.keepers#clear ();
      List.iter
        (fun (name, status) ->
          let row = t.keepers#append () in
          t.keepers#set ~row ~column:t.name_column name;
          t.keepers#set ~row ~column:t.row_markup (roster_markup name status))
        rows
    end;
    t.shown_rows <- rows
  end;
  let selected = App_screen.selected app in
  if selected <> selected_row t then
    (match List.find_index (fun (name, _) -> Some name = selected) rows with
     | Some index -> t.keeper_view#selection#select_path (GTree.Path.create [index])
     | None -> t.keeper_view#selection#unselect_all ());
  t.setting_selection <- false

let set_draft t text =
  if t.draft#text <> text then begin
    t.setting_draft <- true;
    t.draft#set_text text;
    t.setting_draft <- false
  end

let draw_chat t app =
  let chat = Option.bind (App_screen.selected app) (App_screen.chat app) in
  Window_transcript.draw t.transcript chat;
  visibility t.empty (Option.is_none chat);
  visibility t.transcript.scroll (Option.is_some chat);
  match chat with
  | None ->
    t.chat_title#set_text "Keeper 대화";
    set_label t.chat_notice None;
    set_draft t "";
    t.earlier_button#misc#set_sensitive false;
    t.draft#misc#set_sensitive false;
    t.send_button#misc#set_sensitive false
  | Some chat ->
    t.chat_title#set_text chat.keeper;
    set_label t.chat_notice (Option.map Notice_text.notice chat.notice);
    set_draft t chat.draft;
    t.earlier_button#misc#set_sensitive (Chat_screen.can_load_earlier chat);
    t.draft#misc#set_sensitive true;
    t.send_button#misc#set_sensitive (not (Chat_screen.sending chat))

let window_notice app =
  let connection =
    match App_screen.connection app with
    | Identifying _ -> Some "서버에 연결하고 있습니다."
    | Unidentified { failure; _ } -> Some ("연결 확인 · " ^ Notice_text.identify_failure failure ^ " 새로고침으로 다시 시도해 주세요.")
    | Loading | Disconnected _ | Connected _ -> None
  in
  let roster =
    match App_screen.roster app with
    | Some (Error failure) -> Some ("Keeper 목록 · " ^ Notice_text.read_failure failure)
    | Some (Ok _) | None -> None
  in
  match List.filter_map Fun.id [connection; App_screen.notice app; roster] with
  | [] -> None
  | lines -> Some (String.concat "\n" lines)

let connection_text settings =
  match Uri.host settings.Masc_desktop_store.Settings.server, Uri.port settings.server with
  | Some host, Some port -> Printf.sprintf "%s · %d" host port
  | Some host, None -> host
  | None, _ -> ""

let draw t app =
  set_label t.notice (window_notice app);
  match App_screen.connection app with
  | Loading ->
    visibility t.login true;
    visibility t.main false;
    t.connect_box#misc#set_sensitive false
  | Disconnected { problem; server_text } ->
    visibility t.login true;
    visibility t.main false;
    t.connect_box#misc#set_sensitive true;
    if t.server_entry#text = "" then t.server_entry#set_text server_text;
    set_label t.connect_problem problem
  | Identifying { settings; _ } | Unidentified { settings; _ } | Connected { settings; _ } ->
    visibility t.login false;
    visibility t.main true;
    t.connection_label#set_text (connection_text settings);
    draw_roster t app;
    draw_chat t app
