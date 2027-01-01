open Masc_tui_core
open Masc_tui_protocol
open Wire_models
open Wire_models_write

type orders_for = Keepers_go of string list | Users_go of string
type keepers_of = { order : string option; marked : string list }
type 'a finder = { subject : 'a; query : string; chosen : string option }
type does = Save of Models_edit.t | Write of Models_value.t | Remove of string

type cost =
  | Steps of { steps : lone_step list; cursor : int; is_changed : bool }
  | Whole_orders of string list

type t =
  | Model of Models_choice.t
  | Keepers of keepers_of finder
  | Orders of orders_for finder
  | Find of Models_find.t
  | Menu of { row : Models_rows.t; chosen : does option }
  | Value of { value : Models_value.t; text : string; opened_with : string }
  | Connect of Models_connect.t
  | Get_in of { entry : Models_entry.t; behind : Models_connect.t option }
  | Joining of Models_save.joining
  | Check of Models_check.t
  | Disconnect of { account : string; cost : cost }
  | Remove_login of {
      kept : Models_connect.kept;
      behind : Models_connect.t;
      attempt : int option;
    }

let takes_text = function
  | Model _ | Keepers _ | Orders _ | Find _ | Value _ -> true
  | Connect connect -> Models_connect.takes_text connect
  | Get_in { entry; _ } -> Models_entry.takes_text entry
  | Menu _ | Joining _ | Check _ | Disconnect _ | Remove_login _ -> false

let awaits_login = function
  | Get_in { entry; _ } -> Models_entry.awaits_login entry
  | Model _ | Keepers _ | Orders _ | Find _ | Value _ | Connect _ | Menu _ | Joining _ | Check _
  | Disconnect _ | Remove_login _ ->
      false

let joining = function
  | Joining joining -> Some joining
  | Model _ | Keepers _ | Orders _ | Find _ | Value _ | Connect _ | Menu _ | Get_in _ | Check _
  | Disconnect _ | Remove_login _ ->
      None

let unread ~why = function
  | Connect (Reading _) -> Connect (Unread why)
  | ( Connect (Unread _ | Open _)
    | Model _ | Keepers _ | Orders _ | Find _ | Value _ | Menu _ | Get_in _ | Joining _ | Check _
    | Disconnect _ | Remove_login _ ) as panel ->
      panel

(* {1 Lists} *)

let keeper_name (k : keeper) = k.name
let order_name (o : order) = o.name

let left ~query ~name ~words items =
  let whole, others =
    List.filter (fun item -> Models_words.matches ~query (words item)) items
    |> List.partition (fun item -> String.equal (name item) query)
  in
  whole @ others

let keepers (settings : Wire_models.t) (finder : keepers_of finder) =
  let here (k : keeper) =
    Option.is_some k.order && Option.equal String.equal k.order finder.subject.order
  in
  let first, others = List.partition here settings.keepers in
  left ~query:finder.query ~name:keeper_name
    ~words:(fun (k : keeper) -> k.name :: Option.to_list k.order)
    (first @ others)

let orders settings (finder : orders_for finder) =
  let { Models_rows.used; unused } = Models_rows.orders settings in
  let is_removed (o : order) =
    match finder.subject with
    | Users_go order -> String.equal order o.name
    | Keepers_go _ -> false
  in
  left ~query:finder.query ~name:order_name
    ~words:(fun (o : order) -> [ o.name ])
    (List.filter (fun o -> not (is_removed o)) (used @ unused))

let from_first_keeper settings finder =
  { finder with chosen = Models_pick.first keeper_name (keepers settings finder) }

(* The orders without those one of the Keepers is on: there Enter would move nobody. *)
let elsewhere (settings : Wire_models.t) (finder : orders_for finder) =
  let is_theirs (o : order) =
    match finder.subject with
    | Users_go _ -> false
    | Keepers_go names ->
        List.exists
          (fun (k : keeper) ->
            List.mem k.name names && Option.equal String.equal k.order (Some o.name))
          settings.keepers
  in
  List.filter (fun o -> not (is_theirs o)) (orders settings finder)

let from_first_order settings finder =
  let found = orders settings finder in
  (* Of what was typed, the first is meant, whoever is on it. *)
  let first =
    match elsewhere settings finder with
    | _ :: _ as others when String.equal finder.query "" -> others
    | [] | _ :: _ -> found
  in
  { finder with chosen = Models_pick.first order_name first }

let find_keepers settings order =
  let subject = { order; marked = [] } in
  Keepers (from_first_keeper settings { subject; query = ""; chosen = None })

let find_keeper name =
  Keepers { subject = { order = None; marked = [] }; query = name; chosen = Some name }

let find_order settings ~from subject =
  let finder = { subject; query = ""; chosen = None } in
  let is_from (o : order) = Option.equal String.equal from (Some o.name) in
  match List.find_opt is_from (elsewhere settings finder) with
  | Some here -> Orders { finder with chosen = Some here.name }
  | None -> Orders (from_first_order settings finder)

let write settings value =
  let now = Models_value.now settings value in
  Value { value; text = now; opened_with = now }

let cost settings account ~is_changed =
  let steps = Models_disconnected.only_of settings account in
  match Models_disconnected.emptied settings steps with
  | [] -> Steps { steps; cursor = 0; is_changed }
  | _ :: _ as orders -> Whole_orders orders

let disconnect settings account =
  Disconnect { account; cost = cost settings account ~is_changed:false }

let retire_listings = function
  | Model choice -> Model (Models_choice.retire_listings choice)
  | ( Keepers _ | Orders _ | Find _ | Menu _ | Value _ | Connect _ | Get_in _
    | Joining _ | Check _ | Disconnect _ | Remove_login _ ) as panel -> panel

let follow ~(before : Wire_models.t) ~(after : Wire_models.t) panel =
  let still_there =
    List.filter (fun name ->
        List.exists (fun (k : keeper) -> String.equal k.name name) after.keepers)
  in
  match panel with
  | Model choice -> Model (Models_choice.follow ~before ~after choice)
  | Keepers finder ->
      let marked = still_there finder.subject.marked in
      Keepers { finder with subject = { finder.subject with marked } }
  | Orders ({ subject = Keepers_go names; _ } as finder) ->
      Orders { finder with subject = Keepers_go (still_there names) }
  (* Other steps can call only this account by now, and nobody has agreed to those. *)
  | Disconnect { account; cost = stood } when not (String.equal before.revision after.revision)
    -> (
      let same_models = List.for_all (Models_disconnected.is_same_model ~before ~after) in
      match stood, cost after account ~is_changed:true with
      | Steps { steps; _ }, Steps { steps = now; _ } when steps = now && same_models steps ->
          panel
      | (Steps _ | Whole_orders _), now -> Disconnect { account; cost = now })
  | Find finder -> Find (Models_find.follow ~before ~after finder)
  | Orders { subject = Users_go _; _ }
  | Menu _ | Value _ | Connect _ | Get_in _ | Joining _ | Check _ | Disconnect _
  | Remove_login _ ->
      panel

(* {1 The menu of a line} *)

type item = { words : Say.t; now : string; does : does }

let item_does item = item.does
let item ~ko ~en does = { words = Say.make ~ko ~en; now = ""; does }

let value settings ~ko ~en value =
  { words = Say.make ~ko ~en; now = Models_value.now settings value; does = Write value }

(* Nothing to choose while there is no spare order, except to take the word back. *)
let going_on (settings : Wire_models.t) name =
  let turn takes_spare = Save (Set (Set_takes_spare { order = name; takes_spare })) in
  let is_it (o : order) = String.equal o.name name in
  match List.find_opt is_it settings.orders, settings.spare_order with
  | Some { takes_spare = false; _ }, (Some _ | None) ->
      [ item ~ko:"예비 순서로 넘어가기" ~en:"Go on to the spare order" (turn true) ]
  | Some { takes_spare = true; _ }, Some spare when not (String.equal spare name) ->
      [ item ~ko:"예비 순서로 넘어가지 않기" ~en:"Stay off the spare order" (turn false) ]
  | Some { takes_spare = true; _ }, (Some _ | None) | None, (Some _ | None) -> []

let order_menu (settings : Wire_models.t) order =
  let is which = Option.equal String.equal which (Some order) in
  let everybody_is_here =
    List.for_all (fun (k : keeper) -> k.follows_default) settings.keepers
    && is settings.default_order
  in
  List.concat
    [
      [ value settings ~ko:"컨텍스트 상한" ~en:"Context limit" (Context_of_order order) ];
      (if everybody_is_here || settings.keepers = [] then []
       else
         [
           item ~ko:"모든 Keeper에 적용" ~en:"Apply to all Keepers"
             (Save (For_everybody order));
         ]);
      (if is settings.default_order then []
       else
         [
           item ~ko:"기본 순서로 지정"
             ~en:"Set as default order"
             (Save (Set (Set_default { order })));
         ]);
      [
        (if is settings.spare_order then
           item ~ko:"예비 순서 해제" ~en:"Clear spare order"
             (Save (Set (Set_spare { order = None })))
         else
           item ~ko:"예비 순서로 지정" ~en:"Set as spare order"
             (Save (Set (Set_spare { order = Some order }))));
      ];
      going_on settings order;
      [
        item ~ko:"이름 변경" ~en:"Rename" (Write (Name_of_order order));
        item ~ko:"삭제" ~en:"Delete" (Remove order);
      ];
    ]

let job_menu (settings : Wire_models.t) (job : job) =
  let follow =
    match job.steps, settings.default_order with
    | Own _, Some _ ->
        [
          item ~ko:"기본 순서로 되돌리기" ~en:"Follow default order"
            (Save (Follow_default job.name));
        ]
    | (Own _ | Followed _ | No_steps), (Some _ | None) -> []
  in
  let turn enabled = Save (Set (Enable_job { job = job.name; enabled })) in
  let length ~ko ~en = value settings ~ko ~en (Answer_of_job job.name) in
  match job.steps, job.enabled, settings.default_order with
  (* With no model to go by, the server neither turns it on nor takes a limit. *)
  | No_steps, false, _ | No_steps, true, None -> []
  | No_steps, true, Some _ -> (
      match job.lacks with
      | Some Table ->
          [
            item ~ko:"기본 순서 따르기" ~en:"Follow default order"
              (Save (Follow_default job.name));
            item ~ko:"끄기" ~en:"Turn off" (turn false);
          ]
      | Some (Output_limit | Wire_models.Model | Able_account) | None ->
          [ length ~ko:"출력 길이 설정" ~en:"Set max output length" ])
  (* One that needs a limit cannot be turned on before it has one. *)
  | (Own _ | Followed _), false, _ ->
      item ~ko:"켜기" ~en:"Turn on" (turn true)
      :: length ~ko:"출력 길이" ~en:"Max output length"
      :: follow
  | (Own _ | Followed _), true, _ ->
      List.concat
        [
          [ length ~ko:"출력 길이" ~en:"Max output length" ];
          follow;
          (if job.required then [] else [ item ~ko:"끄기" ~en:"Turn off" (turn false) ]);
        ]

let account_menu settings (service : service) (account : account) =
  let name = account.name in
  let placed =
    if service.undecided then []
    else if Option.is_some account.place then
      [
        item
          ~ko:(service.label ^ " 계정 순서에서 제외")
          ~en:(Printf.sprintf "Exclude from %s account order" service.label)
          (Save (Keep_aside { service = service.name; account = name }));
      ]
    else
      [
        item
          ~ko:(service.label ^ " 계정 순서에 포함")
          ~en:(Printf.sprintf "Include in %s account order" service.label)
          (Save (Put_in_order { service = service.name; account = name }));
      ]
  in
  let turn enabled = Save (Set (Enable_account { account = name; enabled })) in
  placed
  @ [
      item ~ko:"이름 변경" ~en:"Rename" (Write (Label_of_account name));
      value settings ~ko:"동시 호출 제한" ~en:"Concurrency limit" (Calls_of_account name);
      (if account.enabled then item ~ko:"끄기" ~en:"Turn off" (turn false)
       else item ~ko:"켜기" ~en:"Turn on" (turn true));
    ]

let menu (settings : Wire_models.t) (row : Models_rows.t) =
  match row with
  | Order order when List.exists (fun o -> String.equal (order_name o) order) settings.orders
    ->
      order_menu settings order
  | Job name ->
      List.concat_map
        (fun (j : job) ->
          if String.equal j.name name then job_menu settings j else [])
        settings.jobs
  | Account { service; account } ->
      List.concat_map
        (fun (s : service) ->
          if String.equal s.name service then
            List.concat_map
              (fun (a : account) ->
                if String.equal a.name account then account_menu settings s a else [])
              s.accounts
          else [])
        settings.services
  | Without_order | Order _ | Step _ | Empty_seat _ | Unused_orders | Context_cap
  | Service _ | Described _ | Off_services | Follows_default _ | Quiet_jobs ->
      []

let open_menu settings row =
  Menu { row; chosen = Models_pick.first item_does (menu settings row) }

let menu_title settings (row : Models_rows.t) =
  match row with
  | Order name -> Models_words.owner (In_order name)
  | Job name | Follows_default name -> Models_words.owner (In_job name)
  | Step { owner; _ } -> Models_words.owner owner
  | Empty_seat seat -> Models_words.owner (In_seat seat)
  | Account { service; account } ->
      let service = Models_words.service settings service in
      let account = Models_words.account settings account in
      Say.make
        ~ko:(Printf.sprintf "%s 「%s」 계정" service account)
        ~en:(Printf.sprintf "%s account “%s”" service account)
  | Service service -> Say.literal (Models_words.service settings service)
  | Described { model; _ } -> Say.literal model
  | Without_order | Unused_orders | Context_cap | Off_services | Quiet_jobs ->
      Say.literal ""

let lost settings panel =
  let among key chosen items =
    let is_gone = Option.is_some chosen && Option.is_none (Models_pick.index key chosen items) in
    if is_gone && items <> [] then Some Models_words.choose_again else None
  in
  match panel with
  | Model _ | Value _
  | Connect (Reading _ | Unread _ | Open { page = Choosing _ | Own _; _ })
  | Get_in _ | Joining _ | Check _ | Disconnect _ | Remove_login _ ->
      None
  | Connect (Open { page = Placing { chosen; _ }; _ }) ->
      among Fun.id chosen (Models_connect.places settings)
  | Keepers finder -> among keeper_name finder.chosen (keepers settings finder)
  | Orders finder -> among order_name finder.chosen (orders settings finder)
  | Find finder ->
      among Models_find.leads finder.chosen (Models_find.lines settings finder)
  | Menu { row; chosen } -> (
      match menu settings row with
      | [] -> Some (Say.make ~ko:"더 이상 존재하지 않습니다." ~en:"No longer available.")
      | _ :: _ as items -> among item_does chosen items)
