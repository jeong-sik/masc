open Masc_tui_core
open Masc_tui_protocol
open Wire_models
open Wire_models_write

type orders_for = Keepers_go of string list | Users_go of string
type keepers_of = { order : string option; marked : string list }
type 'a finder = { subject : 'a; query : string; cursor : int }

type cost =
  | Not_asked
  | Steps of Wire_models_answer.place list
  | Whole_orders of string list

type t =
  | Model of Models_choice.t
  | Keepers of keepers_of finder
  | Orders of orders_for finder
  | Menu of { row : Models_rows.t; cursor : int }
  | Value of { value : Models_value.t; text : string }
  | Connect of Models_connect.t
  | Get_in of { entry : Models_entry.t; behind : Models_connect.t option }
  | Check of Models_check.t
  | Disconnect of { account : string; cost : cost }
  | Remove_login of {
      kept : Models_connect.kept;
      behind : Models_connect.t;
      is_sent : bool;
    }

let takes_text = function
  | Model _ | Keepers _ | Orders _ | Value _ -> true
  | Connect connect -> Models_connect.takes_text connect
  | Get_in { entry; _ } -> Models_entry.takes_text entry
  | Menu _ | Check _ | Disconnect _ | Remove_login _ -> false

let awaits_login = function
  | Get_in { entry; _ } -> Models_entry.awaits_login entry
  | Model _ | Keepers _ | Orders _ | Value _ | Connect _ | Menu _ | Check _ | Disconnect _
  | Remove_login _ ->
      false

(* {1 Lists} *)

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
  left ~query:finder.query
    ~name:(fun (k : keeper) -> k.name)
    ~words:(fun (k : keeper) -> k.name :: Option.to_list k.order)
    (first @ others)

let orders settings (finder : orders_for finder) =
  let { Models_rows.used; unused } = Models_rows.orders settings in
  let is_removed (o : order) =
    match finder.subject with
    | Users_go order -> String.equal order o.name
    | Keepers_go _ -> false
  in
  left ~query:finder.query
    ~name:(fun (o : order) -> o.name)
    ~words:(fun (o : order) -> [ o.name ])
    (List.filter (fun o -> not (is_removed o)) (used @ unused))

let find subject = { subject; query = ""; cursor = 0 }
let find_keepers order = Keepers (find { order; marked = [] })

let find_keeper name =
  Keepers { (find { order = None; marked = [] }) with query = name }

let write settings value = Value { value; text = Models_value.now settings value }

let find_order (settings : Wire_models.t) ~from subject =
  let finder = find subject in
  let now =
    match subject with
    | Users_go _ | Keepers_go [] -> None
    | Keepers_go (name :: _) ->
        Option.bind
          (List.find_opt (fun (k : keeper) -> String.equal k.name name) settings.keepers)
          (fun (k : keeper) -> k.order)
  in
  let target = match from with Some _ -> from | None -> now in
  let is_target (o : order) = Option.equal String.equal target (Some o.name) in
  let cursor =
    Option.value ~default:0 (List.find_index is_target (orders settings finder))
  in
  Orders { finder with cursor }

(* The place of the item the cursor was on, in the list as it is now. *)
let same_place name before after cursor =
  let same item = String.equal (name item) in
  match List.nth_opt before cursor with
  | None -> cursor
  | Some item ->
      Option.value ~default:cursor
        (List.find_index (fun other -> same other (name item)) after)

let follow ~before ~after = function
  | Model choice -> Model (Models_choice.follow ~before ~after choice)
  | Keepers finder ->
      let name (k : keeper) = k.name in
      let cursor =
        same_place name (keepers before finder) (keepers after finder) finder.cursor
      in
      Keepers { finder with cursor }
  | Orders finder ->
      let name (o : order) = o.name in
      let cursor =
        same_place name (orders before finder) (orders after finder) finder.cursor
      in
      Orders { finder with cursor }
  | Connect connect -> Connect (Models_connect.follow ~before ~after connect)
  | (Menu _ | Value _ | Get_in _ | Check _ | Disconnect _ | Remove_login _) as panel -> panel

(* {1 The menu of a line} *)

type does =
  | Save of Models_edit.t
  | Write of Models_value.t
  | Remove of string

type item = { words : Say.t; now : string; does : does }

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
  | (Own _ | Followed _), false, _ -> [ item ~ko:"켜기" ~en:"Turn on" (turn true) ]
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
        item ~ko:"이름을 적은 순서에서만 쓰기" ~en:"Use only where it is named"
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
      value settings ~ko:"한 번에 부르는 수" ~en:"Calls at once" (Calls_of_account name);
      (if account.enabled then item ~ko:"끄기" ~en:"Turn off" (turn false)
       else item ~ko:"켜기" ~en:"Turn on" (turn true));
    ]

let menu (settings : Wire_models.t) (row : Models_rows.t) =
  match row with
  | Order order -> order_menu settings order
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
  | Without_order | Step _ | Empty_seat _ | Unused_orders | Context_cap | Service _
  | Described _ | Off_services | Follows_default _ ->
      []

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
  | Without_order | Unused_orders | Context_cap | Off_services -> Say.literal ""
