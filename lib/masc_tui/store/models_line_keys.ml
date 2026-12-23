open Masc_tui_core
open Masc_tui_protocol
open Wire_models
open Wire_models_write
open Models_binding

let open_model settings purpose =
  show (Models_panel.Model (Models_choice.start settings purpose))

let write settings value = show (Models_panel.write settings value)

let order_keys ~count edit =
  if count < 2 then []
  else
    [
      pair "< >" ~ko:"차례 옮기기" ~en:"Move"
        [
          (Letter "<", save (edit Models_edit.Earlier));
          (Letter ">", save (edit Models_edit.Later));
        ];
    ]

let add settings owner =
  on "+" ~ko:"모델 더하기" ~en:"Add a model" (open_model settings (Add owner))

let only_model =
  Say.make
    ~ko:"하나뿐인 모델이라 뺄 수 없습니다. 순서를 지우려면 이름 줄에서 d를 누르세요."
    ~en:"This is the only model. To remove the order, press d on its name."

let take_out at ~count =
  if count > 1 then on "d" ~ko:"빼기" ~en:"Take out" (save (Remove_step at))
  else refuses "d" only_model

let step settings (at : Models_edit.at) =
  let count =
    match Models_edit.steps settings at.owner with
    | Ok steps -> List.length steps
    | Error _ -> 0
  in
  let ({ service; model; request; _ } : spec) = at.was in
  List.concat
    [
      [ on ~key:Enter "Enter" ~ko:"바꾸기" ~en:"Change" (open_model settings (Change at)) ];
      order_keys ~count (fun by -> Move_step { at; by });
      [
        add settings at.owner;
        take_out at ~count;
        on "e" ~ko:"모두 바꾸기" ~en:"Replace everywhere"
          (open_model settings (Everywhere { service; model }));
      ];
      (match request with
       | [] -> []
       | _ :: _ ->
           [ on "x" ~ko:"보내는 값 빼기" ~en:"Drop sent values" (save (Drop_values at)) ]);
    ]

let folds (store : Models_store.t) change ~is_open =
  let act = quiet (Models_store.fold (change store.place.folds)) in
  if is_open then on ~key:Enter "Enter" ~ko:"접기" ~en:"Hide" act
  else on ~key:Enter "Enter" ~ko:"보기" ~en:"Show" act

let service (settings : Wire_models.t) name =
  match List.find_opt (fun (s : service) -> String.equal s.name name) settings.services with
  | None -> []
  | Some { undecided = true; start; _ } ->
      [
        on ~key:Enter "Enter" ~ko:"이 순서로 쓰기" ~en:"Use this order"
          (save (Start_from { service = name; start }));
      ]
  | Some { start = First; _ } ->
      [
        on ~key:Enter "Enter" ~ko:"Keeper마다 나눠서 부르기" ~en:"Spread over Keepers"
          (save (Start_from { service = name; start = By_keeper }));
      ]
  | Some { start = By_keeper; _ } ->
      [
        on ~key:Enter "Enter" ~ko:"1번 계정부터 부르기" ~en:"Start from account 1"
          (save (Start_from { service = name; start = First }));
      ]

let account settings ~service ~account =
  let found =
    List.find_map
      (fun (s : service) ->
        if String.equal s.name service then
          Option.map
            (fun a -> (s, a))
            (List.find_opt (fun (a : account) -> String.equal a.name account) s.accounts)
        else None)
      settings.services
  in
  match found with
  | None -> []
  | Some (s, a) ->
      let in_order = Models_edit.account_order s in
      let moves =
        if List.exists (String.equal account) in_order then
          order_keys ~count:(List.length in_order) (fun by ->
              Move_account { service; account; by })
        else []
      in
      (* The app's own key: accounts are connected and signed in to there. *)
      let login =
        if Models_standing.needs_login ~enabled:a.enabled a.standing then
          [ pair "@" ~ko:"다시 로그인" ~en:"Sign in again" [] ]
        else []
      in
      login @ moves

let described settings ~service ~model =
  let { Models_reach.owners; _ } = Models_reach.places settings ~service ~model in
  let forget =
    match owners with
    | [] ->
        on "d" ~ko:"지우기" ~en:"Remove" (save (Set (Forget_model { service; model })))
    | _ :: _ ->
        let names = Say.concat ~sep:", " (List.map Models_words.owner owners) in
        refuses "d"
          (Say.make
             ~ko:(Printf.sprintf "%s 모델을 아직 부르는 곳이 있습니다: %s" model names.ko)
             ~en:(Printf.sprintf "%s is still called by %s." model names.en))
  in
  [
    on ~key:Enter "Enter" ~ko:"컨텍스트 적기" ~en:"Set its context"
      (open_model settings (Describe { service; model }));
    forget;
  ]

let menu settings row =
  on ~key:Enter "Enter" ~ko:"설정" ~en:"Settings"
    (show (Models_panel.open_menu settings row))

let bindings (store : Models_store.t) (settings : Wire_models.t) (row : Models_rows.t) =
  match row with
  | Without_order _ when settings.orders = [] -> []
  | Without_order apart ->
      let names =
        List.map (fun (k : keeper) -> k.name) (Models_rows.without_order settings apart)
      in
      [
        on ~key:Enter "Enter" ~ko:"순서 정하기" ~en:"Give them an order"
          (show (Models_panel.find_order settings ~from:None (Keepers_go names)));
      ]
  | Order name ->
      [
        menu settings row;
        add settings (In_order name);
        on "d" ~ko:"지우기" ~en:"Remove" (remove_order settings name);
      ]
  | Step at -> step settings at
  | Unused_orders ->
      let is_open = store.place.folds.unused in
      [ folds store (fun f -> { f with unused = not f.unused }) ~is_open ]
  | Context_cap ->
      [ on ~key:Enter "Enter" ~ko:"바꾸기" ~en:"Change" (write settings Context_of_every_order) ]
  | Service name -> service settings name
  | Account { service; account = name } ->
      menu settings row :: account settings ~service ~account:name
  | Described { service; model } -> described settings ~service ~model
  | Off_services ->
      let is_open = store.place.folds.off in
      [ folds store (fun f -> { f with off = not f.off }) ~is_open ]

let nothing_chosen =
  let letters = List.map (fun letter -> Letter letter) [ "+"; "<"; ">"; "d"; "e"; "x" ] in
  let says_so key = (key, tell Models_words.choose_again) in
  [
    pair "↑↓" ~ko:"고르기" ~en:"Choose" [];
    { hint = None; keys = List.map says_so (Enter :: letters) };
  ]
