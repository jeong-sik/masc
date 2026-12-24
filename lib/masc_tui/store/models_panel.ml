open Masc_tui_core
open Masc_tui_protocol
open Wire_models
open Wire_models_write

type orders_for = Keepers_go of string list | Users_go of string
type keepers_of = { order : string option; marked : string list }
type 'a finder = { subject : 'a; query : string; chosen : string option }
type does = Save of Models_edit.t | Write of Models_value.t | Remove of string

type cost =
  | Not_asked
  | Steps of { steps : lone_step list; cursor : int }
  | Whole_orders of string list

type t =
  | Model of Models_choice.t
  | Keepers of keepers_of finder
  | Orders of orders_for finder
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
  | Model _ | Keepers _ | Orders _ | Value _ -> true
  | Connect connect -> Models_connect.takes_text connect
  | Get_in { entry; _ } -> Models_entry.takes_text entry
  | Menu _ | Joining _ | Check _ | Disconnect _ | Remove_login _ -> false

let awaits_login = function
  | Get_in { entry; _ } -> Models_entry.awaits_login entry
  | Model _ | Keepers _ | Orders _ | Value _ | Connect _ | Menu _ | Joining _ | Check _
  | Disconnect _ | Remove_login _ ->
      false

let joining = function
  | Joining joining -> Some joining
  | Model _ | Keepers _ | Orders _ | Value _ | Connect _ | Menu _ | Get_in _ | Check _
  | Disconnect _ | Remove_login _ ->
      None

let unread ~why = function
  | Connect Reading -> Connect (Unread why)
  | ( Connect (Unread _ | Open _)
    | Model _ | Keepers _ | Orders _ | Value _ | Menu _ | Get_in _ | Joining _ | Check _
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

let from_first_order settings finder =
  { finder with chosen = Models_pick.first order_name (orders settings finder) }

let find_keepers settings order =
  let subject = { order; marked = [] } in
  Keepers (from_first_keeper settings { subject; query = ""; chosen = None })

let find_keeper name =
  Keepers { subject = { order = None; marked = [] }; query = name; chosen = Some name }

let find_order (settings : Wire_models.t) ~from subject =
  let finder = { subject; query = ""; chosen = None } in
  let now =
    match subject with
    | Users_go _ | Keepers_go [] -> None
    | Keepers_go (name :: _) ->
        Option.bind
          (List.find_opt (fun (k : keeper) -> String.equal k.name name) settings.keepers)
          (fun (k : keeper) -> k.order)
  in
  let target = match from with Some _ -> from | None -> now in
  match Models_pick.index order_name target (orders settings finder) with
  | Some _ -> Orders { finder with chosen = target }
  | None -> Orders (from_first_order settings finder)

let write settings value =
  let now = Models_value.now settings value in
  Value { value; text = now; opened_with = now }

(* By what the settings say. The server names the steps itself once it is asked. *)
let cost_in (settings : Wire_models.t) account =
  let steps = Models_edit.lone_steps settings ~account in
  let is_emptied (o : order) =
    let is_its = function
      | In_an_order { order; step = _ } -> String.equal order o.name
      | In_a_job _ | In_a_seat _ -> false
    in
    o.steps <> [] && List.compare_lengths (List.filter is_its steps) o.steps = 0
  in
  match List.filter is_emptied settings.orders, steps with
  | (_ :: _ as orders), _ -> Whole_orders (List.map order_name orders)
  | [], _ :: _ -> Steps { steps; cursor = 0 }
  | [], [] -> Not_asked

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
  | Disconnect { account; cost = Steps _ | Whole_orders _ } ->
      let cost = cost_in after account in
      if cost = cost_in before account then panel else Disconnect { account; cost }
  | Orders { subject = Users_go _; _ }
  | Menu _ | Value _ | Connect _ | Get_in _ | Joining _ | Check _
  | Disconnect { cost = Not_asked; _ }
  | Remove_login _ ->
      panel

(* {1 The menu of a line} *)

type item = { words : Say.t; now : string; does : does }

let item_does item = item.does
let item ~ko ~en does = { words = Say.make ~ko ~en; now = ""; does }

let value settings ~ko ~en value =
  { words = Say.make ~ko ~en; now = Models_value.now settings value; does = Write value }

let order_menu (settings : Wire_models.t) order =
  let is which = Option.equal String.equal which (Some order) in
  let everybody_is_here =
    List.for_all (fun (k : keeper) -> k.follows_default) settings.keepers
    && is settings.default_order
  in
  List.concat
    [
      (if everybody_is_here || settings.keepers = [] then []
       else
         [
           item ~ko:"모든 Keeper가 쓰기" ~en:"Use for every Keeper"
             (Save (For_everybody order));
         ]);
      (if is settings.default_order then []
       else
         [
           item ~ko:"따로 정하지 않은 Keeper가 쓰기"
             ~en:"Make it the default"
             (Save (Set (Set_default { order })));
         ]);
      [
        (if is settings.spare_order then
           item ~ko:"막혔을 때 쓰지 않기" ~en:"Stop using it as the spare"
             (Save (Set (Set_spare { order = None })))
         else
           item ~ko:"다른 순서가 막혔을 때 쓰기" ~en:"Use when another order fails"
             (Save (Set (Set_spare { order = Some order }))));
        item ~ko:"이름 바꾸기" ~en:"Rename" (Write (Name_of_order order));
        value settings ~ko:"컨텍스트" ~en:"Context" (Context_of_order order);
        item ~ko:"지우기" ~en:"Remove" (Remove order);
      ];
    ]

let job_menu (settings : Wire_models.t) (job : job) =
  let turn enabled = Save (Set (Enable_job { job = job.name; enabled })) in
  let length ~ko ~en = value settings ~ko ~en (Answer_of_job job.name) in
  match job.steps, job.enabled, settings.default_order with
  (* With no model to go by, the server neither turns it on nor takes a limit. *)
  | No_steps, false, _ | No_steps, true, None -> []
  | No_steps, true, Some _ ->
      [ length ~ko:"답 길이 정하기" ~en:"Set its answer length" ]
  (* One that needs a limit cannot be turned on before it has one. *)
  | (Own _ | Followed _), false, _ ->
      [
        item ~ko:"켜기" ~en:"Turn on" (turn true);
        length ~ko:"답 길이" ~en:"Answer length";
      ]
  | (Own _ | Followed _), true, default ->
      let follow =
        match job.steps, default with
        | Own _, Some _ ->
            [
              item ~ko:"기본 순서로 되돌리기" ~en:"Follow the default order"
                (Save (Follow_default job.name));
            ]
        | (Own _ | Followed _ | No_steps), (Some _ | None) -> []
      in
      List.concat
        [
          [ length ~ko:"답 길이" ~en:"Answer length" ];
          follow;
          (if job.required then [] else [ item ~ko:"끄기" ~en:"Turn off" (turn false) ]);
        ]

let account_menu settings (service : service) (account : account) =
  let name = account.name in
  let placed =
    if service.undecided then []
    else if Option.is_some account.place then
      [
        item ~ko:"평소에는 빼 두기" ~en:"Keep it aside"
          (Save (Keep_aside { service = service.name; account = name }));
      ]
    else
      [
        item
          ~ko:(service.label ^ " 순서에 넣기")
          ~en:(Printf.sprintf "Put in the %s order" service.label)
          (Save (Put_in_order { service = service.name; account = name }));
      ]
  in
  let turn enabled = Save (Set (Enable_account { account = name; enabled })) in
  placed
  @ [
      item ~ko:"이름 바꾸기" ~en:"Rename" (Write (Label_of_account name));
      value settings ~ko:"동시에 부르는 수" ~en:"Calls at once" (Calls_of_account name);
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
  | Without_order _ | Order _ | Step _ | Empty_seat _ | Unused_orders | Context_cap
  | Service _ | Described _ | Off_services | Follows_default _ ->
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
  | Without_order _ | Unused_orders | Context_cap | Off_services -> Say.literal ""

let lost settings panel =
  let among key chosen items =
    let is_gone = Option.is_some chosen && Option.is_none (Models_pick.index key chosen items) in
    if is_gone && items <> [] then Some Models_words.choose_again else None
  in
  match panel with
  | Model _ | Value _
  | Connect (Reading | Unread _ | Open { page = Choosing _ | Own _; _ })
  | Get_in _ | Joining _ | Check _ | Disconnect _ | Remove_login _ ->
      None
  | Connect (Open { page = Placing { chosen; _ }; _ }) ->
      among Fun.id chosen (Models_connect.places settings)
  | Keepers finder -> among keeper_name finder.chosen (keepers settings finder)
  | Orders finder -> among order_name finder.chosen (orders settings finder)
  | Menu { row; chosen } -> (
      match menu settings row with
      | [] -> Some (Say.make ~ko:"이제 없습니다." ~en:"It is gone.")
      | _ :: _ as items -> among item_does chosen items)
