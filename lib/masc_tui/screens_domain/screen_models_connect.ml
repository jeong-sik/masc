open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_store
open Screen_models_line
open Screen_models_window
module T = Screen_models_text
module Words = Models_connect_words

let resolve view says = Say.resolve view.lang says
let hidden text = if String.equal text "" then "" else Masc_tui_ui.Form.masked_display text
let calm says : Models_sentence.t = { urgent = false; says }
let most_said = 3

(* {1 What there is to connect} *)

let item_line view item =
  let may = Words.may_be_connected item in
  let name_width = if is_wide view then 28 else 20 in
  let right =
    match Words.connected item with
    | 0 -> []
    | count ->
        let words =
          say view
            ~ko:(Printf.sprintf "계정 %d개" count)
            ~en:(Printf.sprintf "%d connected" count)
        in
        [ T.text Faint words; T.gap 1 ]
  in
  T.line ~right
    [
      T.gap (margin + 2);
      T.cell (if may then Plain else Faint) name_width (resolve view (Words.name item));
      T.gap 2;
      T.text (if may then Soft else Faint) (resolve view (Words.how item));
    ]

(* Each part under its title, and which line the cursor is on. *)
let in_parts view items ~cursor =
  let lines, _, at =
    List.fold_left
      (fun (lines, above, at) (index, item) ->
        let part = Words.part item in
        let title =
          if above = Some part then []
          else [ T.line [ T.gap margin; T.text Faint (resolve view (Words.part_title part)) ] ]
        in
        let before = lines @ title in
        let at = if Int.equal index cursor then List.length before else at in
        (before @ [ item_line view item ], Some part, at))
      ([], None, 0)
      (List.mapi (fun index item -> (index, item)) items)
  in
  (lines, at)

let choosing view connections (choosing : Models_connect.choosing) =
  let items = Models_connect.items connections ~query:choosing.query in
  let cursor = Int.max 0 (Int.min (List.length items - 1) choosing.cursor) in
  let items, cursor = in_parts view items ~cursor in
  let foot =
    match Models_connect.current connections choosing with
    | None ->
        [ Models_sentence.urgent ~ko:"일치하는 제공자가 없습니다." ~en:"No provider matches." ]
    | Some item ->
        Models_connect.next view.settings connections choosing item
        |> Words.about view.settings item
        |> List.map calm
  in
  {
    head =
      [
        title view (Say.make ~ko:"모델 계정 연결" ~en:"Connect a model account");
        written view ~hint:(say view ~ko:"제공자 이름" ~en:"Provider name") choosing.query;
      ];
    items;
    cursor = Some cursor;
    foot = sentences view ~most:most_said foot;
  }

(* {1 Where it is called from} *)

let placing view connections (placing : Models_connect.placing) =
  let name ({ model; effort } : Wire_model_connections.suggestion) =
    match effort with
    | None -> model
    | Some effort -> model ^ " " ^ Wire_models.effort_token effort
  in
  let models =
    match Models_connect.models connections placing with
    | [] | [ _ ] -> []
    | _ :: _ :: _ as models ->
        [
          choices view
            ~label:(say view ~ko:"모델" ~en:"Model")
            ~chosen:placing.model.model
            (List.map
               (fun (model : Wire_model_connections.suggestion) -> (model.model, name model))
               models);
        ]
  in
  {
    head = [ title view (Words.place_title placing) ];
    items =
      orders view (Models_connect.orders view.settings)
      @ [ T.line [ T.gap margin; T.text Soft (resolve view Words.no_order) ] ];
    cursor =
      Models_pick.index Fun.id placing.chosen (Models_connect.places view.settings);
    foot =
      models
      @ sentences view ~most:most_said
          (List.map
             (fun says : Models_sentence.t -> { urgent = true; says })
             (Words.place_narrows view.settings connections placing)
          @ List.map calm (Option.to_list (Words.place_about view.settings placing)));
  }

(* {1 A server of one's own} *)

let own view (own : Models_connect.own) =
  let field (which : Models_connect.field) text =
    written view
      ~label:(resolve view (Words.field which))
      ~is_here:(own.field = which)
      ~hint:(resolve view (Words.field_hint own which))
      text
  in
  {
    head =
      [
        title view Models_connect.own_server;
        field Address own.address;
        field Label own.label;
        field Key (hidden own.key);
      ];
    items = [];
    cursor = None;
    foot = sentences view ~most:most_said (Option.to_list (Words.about_address own));
  }

let says_only view title_words says =
  {
    head = [ title view title_words ];
    items = [];
    cursor = None;
    foot = sentences view ~most:most_said says;
  }

let connect view (connect : Models_connect.t) =
  let connecting = Say.make ~ko:"모델 계정 연결" ~en:"Connect a model account" in
  match connect with
  | Reading _ ->
      says_only view connecting
        [
          Models_sentence.calm ~ko:"이 컴퓨터에 있는 로그인과 키를 찾는 중입니다."
            ~en:"Looking for logins and keys on this computer.";
        ]
  | Unread why ->
      let unread = Say.make ~ko:"목록을 읽지 못했습니다." ~en:"Could not read the list." in
      says_only view connecting
        [ { urgent = true; says = Say.concat ~sep:" " [ unread; why ] } ]
  | Open { connections; page = Choosing page } -> choosing view connections page
  | Open { connections; page = Placing page } -> placing view connections page
  | Open { page = Own page; _ } -> own view page

(* {1 Getting in} *)

let get_in view (entry : Models_entry.t) =
  let page =
    match Models_entry.page_of entry with
    | None -> []
    | Some address ->
        let what = resolve view (Models_entry_words.page entry) in
        [
          T.line
            [
              T.gap margin; T.text Soft (what ^ ":"); T.gap 1;
              T.link Accent (address :> string);
            ];
        ]
  in
  let field =
    match Models_entry_words.field_hint entry, entry.way with
    | None, _ -> []
    | Some hint, Key { text; _ } ->
        [ written view ~hint:(resolve view hint) (hidden text) ]
    | Some hint, Login { text; _ } -> [ written view ~hint:(resolve view hint) text ]
    | Some _, Command _ -> []
  in
  (* What the person needs from outside MASC: the command, or what the client
     shows. *)
  let outside =
    match entry.way with
    | Key _ -> []
    | Command command -> [ T.line [ T.gap (margin + 2); T.text Bright command ] ]
    | Login login ->
        List.map
          (fun line -> T.line [ T.gap margin; T.spaced Plain line ])
          (Models_entry.shown login)
  in
  {
    head =
      List.concat
        [
          [ title view (Models_entry_words.title view.settings entry) ];
          sentences view ~most:most_said (Models_entry_words.about entry);
          page;
          field;
        ];
    items = [];
    cursor = None;
    foot = outside;
  }

let joining view ({ label; _ } : Models_save.joining) says =
  says_only view (Words.joining_title label) says

(* {1 Taking one out} *)

let disconnect view ~account (cost : Models_panel.cost) =
  let step lone =
    let model =
      Models_disconnected.spec_of view.settings lone
      |> Option.fold ~none:"" ~some:(fun spec -> resolve view (Models_words.model spec))
    in
    T.line
      [
        T.gap (margin + 2);
        T.text Plain (resolve view (Models_words.lone_step lone));
        T.gap 2;
        T.text Faint model;
      ]
  in
  let items, cursor, foot =
    match cost with
    | Steps { steps = []; _ } | Whole_orders _ -> ([], None, [])
    | Steps { steps; cursor; _ } ->
        ( List.map step steps
        , Some cursor
        , sentences view ~most:most_said (Words.left_empty steps) )
  in
  {
    head =
      title view (Words.disconnect_title view.settings ~account)
      :: sentences view ~most:(2 * most_said)
           (Words.disconnect_about view.settings ~account cost);
    items;
    cursor;
    foot;
  }

(* {1 Removing a login} *)

let remove_login view kept ~is_sent =
  says_only view (Words.remove_title kept) (Words.remove_about kept ~is_sent)
