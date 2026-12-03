(* The GTK window (RFC-native-keeper-chat-clients D6). It draws
   App_screen.t and turns the user's actions into App_screen calls; every
   rule lives in masc_desktop_session. Only the main domain calls this
   module (D6 rule 2). The widgets are GtkTreeView and GtkTextView, the
   ones lablgtk3 binds. *)

open Masc_desktop_chat
open Masc_desktop_session

type t = {
  window : GWindow.window;
  notice : GMisc.label;
  connect_box : GPack.box;
  server_entry : GEdit.entry;
  workspace_choice : GButton.radio_button;
      (** Active: the value is this computer's masc workspace folder;
          otherwise a token (RFC-native-keeper-chat-clients D3). *)
  credential_entry : GEdit.entry;
  connect_problem : GMisc.label;
  main : GPack.paned;
  keepers : GTree.list_store;
  name_column : string GTree.column;
  status_column : string GTree.column;
  keeper_view : GTree.view;
  transcript : GText.buffer;
  transcript_view : GText.view;
  earlier_button : GButton.button;
  chat_notice : GMisc.label;
  draft : GEdit.entry;
  send_button : GButton.button;
  mutable shown_rows : (string * string) list;  (** The Keeper list's rows as drawn: name and status. *)
  mutable drawing : bool;
      (** Set while draw writes the entry, so the entry's own change signal
          is not taken for the user's typing. *)
}

let window_width = 960
let window_height = 640
let keeper_pane_width = 240

(* What the user did, for the caller to turn into App_screen calls. *)
type action =
  | Connect_clicked of { server_text : string; credential : Masc_desktop_store.Settings.credential }
  | Refresh_clicked
  | Disconnect_clicked
  | Keeper_selected of string
  | Draft_changed of string
  | Send_clicked
  | Earlier_clicked

let create ~on_action =
  let window = GWindow.window ~title:"masc" ~width:window_width ~height:window_height () in
  let outer = GPack.vbox ~packing:window#add () in
  let notice = GMisc.label ~xalign:0. ~packing:(outer#pack ~expand:false) () in
  (* The connect form. *)
  let connect_box = GPack.vbox ~spacing:8 ~border_width:24 ~packing:(outer#pack ~expand:true) () in
  ignore (GMisc.label ~text:"서버 주소" ~xalign:0. ~packing:(connect_box#pack ~expand:false) ());
  let server_entry = GEdit.entry ~packing:(connect_box#pack ~expand:false) () in
  ignore (GMisc.label ~text:"로그인" ~xalign:0. ~packing:(connect_box#pack ~expand:false) ());
  let workspace_choice =
    GButton.radio_button ~label:"이 컴퓨터의 masc 작업 폴더" ~active:true ~packing:(connect_box#pack ~expand:false) ()
  in
  ignore
    (GButton.radio_button ~group:workspace_choice#group ~label:"토큰" ~packing:(connect_box#pack ~expand:false) ());
  let credential_entry = GEdit.entry ~packing:(connect_box#pack ~expand:false) () in
  let connect_button = GButton.button ~label:"연결" ~packing:(connect_box#pack ~expand:false) () in
  let connect_problem = GMisc.label ~xalign:0. ~packing:(connect_box#pack ~expand:false) () in
  (* The Keeper list and the chat. *)
  let main = GPack.paned `HORIZONTAL ~packing:(outer#pack ~expand:true) () in
  let left = GPack.vbox ~width:keeper_pane_width () in
  main#pack1 ~resize:false ~shrink:false left#coerce;
  let columns = new GTree.column_list in
  let name_column = columns#add Gobject.Data.string in
  let status_column = columns#add Gobject.Data.string in
  let keepers = GTree.list_store columns in
  let keeper_scroll = GBin.scrolled_window ~hpolicy:`NEVER ~vpolicy:`AUTOMATIC ~packing:(left#pack ~expand:true) () in
  let keeper_view = GTree.view ~model:keepers ~packing:keeper_scroll#add () in
  let text_renderer = GTree.cell_renderer_text [] in
  ignore (keeper_view#append_column (GTree.view_column ~title:"Keeper" ~renderer:(text_renderer, [ ("text", name_column) ]) ()));
  ignore (keeper_view#append_column (GTree.view_column ~title:"상태" ~renderer:(text_renderer, [ ("text", status_column) ]) ()));
  let left_buttons = GPack.hbox ~packing:(left#pack ~expand:false) () in
  let refresh_button = GButton.button ~label:"새로고침" ~packing:left_buttons#add () in
  let disconnect_button = GButton.button ~label:"연결 끊기" ~packing:left_buttons#add () in
  let right = GPack.vbox () in
  main#pack2 ~resize:true ~shrink:false right#coerce;
  let earlier_button = GButton.button ~label:"이전 기록" ~packing:(right#pack ~expand:false) () in
  let transcript_scroll = GBin.scrolled_window ~hpolicy:`NEVER ~vpolicy:`AUTOMATIC ~packing:(right#pack ~expand:true) () in
  let transcript = GText.buffer () in
  let transcript_view = GText.view ~buffer:transcript ~editable:false ~wrap_mode:`WORD_CHAR ~packing:transcript_scroll#add () in
  let chat_notice = GMisc.label ~xalign:0. ~packing:(right#pack ~expand:false) () in
  let send_row = GPack.hbox ~packing:(right#pack ~expand:false) () in
  let draft = GEdit.entry ~packing:(send_row#pack ~expand:true) () in
  let send_button = GButton.button ~label:"보내기" ~packing:(send_row#pack ~expand:false) () in
  let t =
    {
      window;
      notice;
      connect_box;
      server_entry;
      workspace_choice;
      credential_entry;
      connect_problem;
      main;
      keepers;
      name_column;
      status_column;
      keeper_view;
      transcript;
      transcript_view;
      earlier_button;
      chat_notice;
      draft;
      send_button;
      shown_rows = [];
      drawing = false;
    }
  in
  (* A token is hidden as it is typed and gone from the entry once sent; a
     folder stays for the next try. Switching empties the entry, so a
     token typed is never shown as a folder. *)
  ignore
    (workspace_choice#connect#toggled ~callback:(fun () ->
         credential_entry#set_text "";
         credential_entry#set_visibility workspace_choice#active));
  ignore
    (connect_button#connect#clicked ~callback:(fun () ->
         let value = credential_entry#text in
         let credential : Masc_desktop_store.Settings.credential =
           if workspace_choice#active then Workspace value else Token value
         in
         on_action (Connect_clicked { server_text = server_entry#text; credential });
         match credential with
         | Workspace _ -> ()
         | Token _ -> credential_entry#set_text ""));
  ignore (refresh_button#connect#clicked ~callback:(fun () -> on_action Refresh_clicked));
  ignore (disconnect_button#connect#clicked ~callback:(fun () -> on_action Disconnect_clicked));
  ignore
    (keeper_view#selection#connect#changed ~callback:(fun () ->
         match keeper_view#selection#get_selected_rows with
         | path :: _ -> on_action (Keeper_selected (keepers#get ~row:(keepers#get_iter path) ~column:name_column))
         | [] -> ()));
  (* The draft lives in the chat's state: the entry reports each change,
     and draw empties it when the message is taken. *)
  ignore (draft#connect#changed ~callback:(fun () -> if not t.drawing then on_action (Draft_changed draft#text)));
  ignore (send_button#connect#clicked ~callback:(fun () -> on_action Send_clicked));
  ignore (draft#connect#activate ~callback:(fun () -> on_action Send_clicked));
  ignore (earlier_button#connect#clicked ~callback:(fun () -> on_action Earlier_clicked));
  t

let show_only t ~connect =
  if connect then begin
    t.connect_box#misc#show ();
    t.main#misc#hide ()
  end
  else begin
    t.connect_box#misc#hide ();
    t.main#misc#show ()
  end

let set_label (label : GMisc.label) = function
  | Some text ->
    label#set_text text;
    label#misc#show ()
  | None ->
    label#set_text "";
    label#misc#hide ()

(* The roster is drawn again only when its rows change, so a redraw for a
   frame keeps the list's selection. The same Keepers in the same order get
   their status in place, which keeps it too. *)
let draw_roster t (app : App_screen.t) =
  let rows =
    match App_screen.roster app with
    | Some (Ok roster) ->
      List.map (fun (row : Keeper_chat_wire_t.keeper_roster_row) -> (row.name, row.status)) roster.rows
      @ List.map
          (fun (row : Keeper_chat_wire_t.keeper_roster_unreadable_row) -> (row.name, "설정 오류: " ^ row.effective_meta_error.message))
          roster.unreadable
    | Some (Error _) | None -> []
  in
  if rows <> t.shown_rows then begin
    if List.map fst rows = List.map fst t.shown_rows then
      List.iteri
        (fun index (_, status) ->
          t.keepers#set ~row:(t.keepers#get_iter (GTree.Path.create [ index ])) ~column:t.status_column status)
        rows
    else begin
      t.keepers#clear ();
      List.iter
        (fun (name, status) ->
          let row = t.keepers#append () in
          t.keepers#set ~row ~column:t.name_column name;
          t.keepers#set ~row ~column:t.status_column status)
        rows
    end;
    t.shown_rows <- rows
  end

let tool_state = function
  | Live_reply.Running -> "실행 중"
  | Awaiting_result -> "결과 기다림"
  | Unfinished -> "끝나지 않음"

let transcript_text (chat : Chat_screen.t) =
  let rows =
    List.map
      (fun (row : Keeper_chat_wire_t.keeper_chat_history_row) -> Printf.sprintf "[%s]\n%s\n\n" row.role row.content)
      chat.rows
  in
  let sent = match chat.sent_text with Some text -> [ Printf.sprintf "[나]\n%s\n\n" text ] | None -> [] in
  let live =
    match chat.live with
    | None -> []
    | Some live ->
      let tools =
        List.map
          (fun (tool : Live_reply.tool) -> Printf.sprintf "· %s (%s)\n" tool.name (tool_state tool.state))
          (Live_reply.tools live)
      in
      (Printf.sprintf "[%s]\n" chat.keeper :: tools) @ [ Live_reply.text live; "\n" ]
  in
  String.concat "" (rows @ sent @ live)

let set_draft t text =
  if t.draft#text <> text then begin
    t.drawing <- true;
    t.draft#set_text text;
    t.drawing <- false
  end

let draw_chat t (app : App_screen.t) =
  match Option.bind (App_screen.selected app) (App_screen.chat app) with
  | None ->
    t.transcript#set_text "";
    set_label t.chat_notice None;
    set_draft t "";
    t.earlier_button#misc#set_sensitive false;
    t.send_button#misc#set_sensitive false
  | Some chat ->
    let text = transcript_text chat in
    if t.transcript#get_text () <> text then begin
      t.transcript#set_text text;
      ignore (t.transcript_view#scroll_to_iter t.transcript#end_iter)
    end;
    set_label t.chat_notice (Option.map Notice_text.notice chat.notice);
    set_draft t chat.draft;
    t.earlier_button#misc#set_sensitive (Chat_screen.can_load_earlier chat);
    t.send_button#misc#set_sensitive (not (Chat_screen.sending chat))

(* Above the list: a connect still signing in or asking whom the
   credential belongs to, or why that did not work, the scope's own
   notice, and why a Keeper list did not come. *)
let window_notice (app : App_screen.t) =
  let connection =
    match App_screen.connection app with
    | Identifying _ -> Some "서버에 연결하고 있어요."
    | Unidentified { failure; settings = _ } ->
      Some ("연결 확인: " ^ Notice_text.identify_failure failure ^ " 새로고침으로 다시 해 보세요.")
    | Loading | Disconnected _ | Connected _ -> None
  in
  let roster =
    match App_screen.roster app with
    | Some (Error failure) -> Some ("Keeper 목록: " ^ Notice_text.read_failure failure)
    | Some (Ok _) | None -> None
  in
  match List.filter_map Fun.id [ connection; App_screen.notice app; roster ] with
  | [] -> None
  | lines -> Some (String.concat "\n" lines)

let draw t (app : App_screen.t) =
  set_label t.notice (window_notice app);
  match App_screen.connection app with
  | Loading ->
    show_only t ~connect:true;
    t.connect_box#misc#set_sensitive false
  | Disconnected { problem; server_text } ->
    show_only t ~connect:true;
    t.connect_box#misc#set_sensitive true;
    if t.server_entry#text = "" then t.server_entry#set_text server_text;
    set_label t.connect_problem problem
  | Identifying _ | Unidentified _ | Connected _ ->
    show_only t ~connect:false;
    draw_roster t app;
    draw_chat t app
