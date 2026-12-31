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
      pair "< >" ~ko:"순서 이동" ~en:"Move"
        [
          (Letter "<", save (edit Models_edit.Earlier));
          (Letter ">", save (edit Models_edit.Later));
        ];
    ]

let add settings = function
  | In_seat _ -> []
  | (In_order _ | In_job _) as owner ->
      [ on "+" ~ko:"맨 뒤에 추가" ~en:"Add at end" (open_model settings (Add owner)) ]

let try_out about =
  on "t" ~ko:"연결 테스트" ~en:"Test" (Models_store.try_out Asked_for about)

let only_model (settings : Wire_models.t) = function
  | In_order _ ->
      Say.make
        ~ko:"하나뿐인 모델이라 제거할 수 없습니다. 순서를 삭제하려면 이름 줄에서 d를 누르세요."
        ~en:"This is the only model. To delete the order, press d on its name."
  | In_job _ when Option.is_some settings.default_order ->
      Say.make
        ~ko:"하나뿐인 모델이라 제거할 수 없습니다. 기본 순서로 되돌리려면 이름 줄에서 Enter를 누르세요."
        ~en:
          "This is the only model. To follow the default order again, press Enter on the \
           job name."
  | In_job _ | In_seat _ ->
      Say.make ~ko:"하나뿐인 모델이라 제거할 수 없습니다."
        ~en:"This is the only model and cannot be removed."

let take_out settings (at : Models_edit.at) ~count =
  match at.owner with
  | In_seat _ -> on "d" ~ko:"비우기" ~en:"Clear" (save (Remove_step at))
  | (In_order _ | In_job _) as owner ->
      if count > 1 then on "d" ~ko:"제거" ~en:"Remove" (save (Remove_step at))
      else refuses "d" (only_model settings owner)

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
      add settings at.owner;
      [ take_out settings at ~count ];
      (match at.owner with
       | In_order _ -> [ try_out (Step at) ]
       | In_job _ | In_seat _ -> []);
      [
        on "e" ~ko:"모두 바꾸기" ~en:"Replace everywhere"
          (open_model settings (Everywhere { service; model }));
      ];
      (match request with
       | [] -> []
       | _ :: _ ->
           [ on "x" ~ko:"요청 옵션 제거" ~en:"Clear request options" (save (Drop_values at)) ]);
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
        on ~key:Enter "Enter" ~ko:"이 순서로 사용" ~en:"Use this order"
          (save (Start_from { service = name; start }));
      ]
  | Some { start = First; _ } ->
      [
        on ~key:Enter "Enter" ~ko:"Keeper별 분산 배정" ~en:"Distribute across Keepers"
          (save (Start_from { service = name; start = By_keeper }));
      ]
  | Some { start = By_keeper; _ } ->
      [
        on ~key:Enter "Enter" ~ko:"1번 계정부터 호출" ~en:"Start from account 1"
          (save (Start_from { service = name; start = First }));
      ]

let account settings name =
  match Models_words.account_named settings name with
  | None -> []
  | Some (service, account) ->
      let in_order = Models_edit.account_order service in
      let moves =
        if List.exists (String.equal name) in_order then
          order_keys ~count:(List.length in_order) (fun by ->
              Move_account { service = service.name; account = name; by })
        else []
      in
      let has_to_get_in =
        match Models_standing.wants service account with
        | Some (New_login | New_key) -> true
        | Some Its_environment | None -> Models_standing.has_no_program account
      in
      (* A model server that nobody signs in to has nothing to get into, unless
         it turns out to want a key. Only its list of models says so then, and
         names this key. *)
      let again =
        let again = Models_connect_keys.again service account in
        match account.billing with
        | Local when not has_to_get_in -> [ { again with hint = None } ]
        | Local | Subscription | Api_key -> [ again ]
      in
      let tries = if account.enabled then [ try_out (Account name) ] else [] in
      let take_out =
        on "d" ~ko:"연결 끊기" ~en:"Disconnect"
          (show (Models_panel.disconnect settings name))
      in
      if has_to_get_in then again @ moves @ tries @ [ take_out ]
      else moves @ tries @ again @ [ take_out ]

let described settings ~service ~model =
  let { Models_reach.owners; _ } = Models_reach.places settings ~service ~model in
  let forget =
    match owners with
    | [] ->
        on "d" ~ko:"삭제" ~en:"Delete" (save (Set (Forget_model { service; model })))
    | _ :: _ ->
        let names = Say.concat ~sep:", " (List.map Models_words.owner owners) in
        refuses "d"
          (Say.make
             ~ko:(Printf.sprintf "%s 모델을 아직 사용하는 곳이 있습니다: %s" model names.ko)
             ~en:(Printf.sprintf "%s is still used by %s." model names.en))
  in
  [
    on ~key:Enter "Enter" ~ko:"수정" ~en:"Edit"
      (open_model settings (Describe { service; model }));
    forget;
  ]

(* One thing to set is set at once. Several are listed first. *)
let menu settings row =
  match Models_panel.menu settings row with
  | [] -> []
  | [ { does = Save edit; words; _ } ] ->
      [ on ~key:Enter "Enter" ~ko:words.ko ~en:words.en (save edit) ]
  | [ { does = Write value; words; _ } ] ->
      [ on ~key:Enter "Enter" ~ko:words.ko ~en:words.en (write settings value) ]
  | [ { does = Remove _; _ } ] | _ :: _ :: _ ->
      [
        on ~key:Enter "Enter" ~ko:"설정" ~en:"Settings"
          (show (Models_panel.open_menu settings row));
      ]

(* A job that follows the default order leaves it for the model that is added. *)
let one_model settings job =
  on "+" ~ko:"모델 하나만 사용" ~en:"Use single model"
    (open_model settings (Add (In_job job)))

(* One that waits for the length of its answers has that set first. *)
let job (settings : Wire_models.t) row (job : job) =
  let owner = In_job job.name in
  let choose ?key shown =
    on ?key shown ~ko:"모델 선택" ~en:"Choose a model" (open_model settings (Add owner))
  in
  match job.enabled, job.steps, job.lacks with
  | true, No_steps, Some Table when Option.is_some settings.default_order ->
      menu settings row @ [ choose "+" ]
  | true, No_steps, (Some (Model | Able_account | Table) | None) ->
      [ choose ~key:Enter "Enter" ]
  | (true | false), Own _, _ -> menu settings row @ add settings owner
  | (true | false), Followed _, _ -> menu settings row @ [ one_model settings job.name ]
  | true, No_steps, Some Output_limit | false, No_steps, _ -> menu settings row

let bindings (store : Models_store.t) (settings : Wire_models.t) (row : Models_rows.t) =
  match row with
  | Without_order when settings.orders = [] -> []
  | Without_order ->
      let names = List.map (fun (k : keeper) -> k.name) (Models_rows.without_order settings) in
      [
        on ~key:Enter "Enter" ~ko:"순서 정하기" ~en:"Give them an order"
          (show (Models_panel.find_order settings ~from:None (Keepers_go names)));
      ]
  | Order name ->
      menu settings row
      @ add settings (In_order name)
      @ [
          try_out (Order name);
          on "d" ~ko:"삭제" ~en:"Delete" (remove_order settings name);
        ]
  | Step at -> step settings at
  | Empty_seat seat ->
      [
        on ~key:Enter "Enter" ~ko:"모델 선택" ~en:"Choose a model"
          (open_model settings (Add (In_seat seat)));
      ]
  | Unused_orders ->
      let is_open = store.place.folds.unused in
      let unused = List.map (fun (o : order) -> o.name) (Models_rows.orders settings).unused in
      [
        folds store (fun f -> { f with unused = not f.unused }) ~is_open;
        on "d" ~ko:"모두 삭제" ~en:"Delete all" (save (Remove_orders unused));
      ]
  | Context_cap ->
      [ on ~key:Enter "Enter" ~ko:"바꾸기" ~en:"Change" (write settings Context_of_every_order) ]
  | Service name -> service settings name
  | Account { account = name; service = _ } -> menu settings row @ account settings name
  | Described { service; model } -> described settings ~service ~model
  | Off_services ->
      let is_open = store.place.folds.off in
      [ folds store (fun f -> { f with off = not f.off }) ~is_open ]
  | Quiet_jobs ->
      let is_open = store.place.folds.quiet in
      [ folds store (fun f -> { f with quiet = not f.quiet }) ~is_open ]
  | Job name ->
      List.concat_map
        (fun (j : job) -> if String.equal j.name name then job settings row j else [])
        settings.jobs
  | Follows_default job ->
      [
        on ~key:Enter "Enter" ~ko:"모델 따로 지정" ~en:"Use custom models"
          (save (Leave_default { job; without = [] }));
        one_model settings job;
      ]

let another_line = pair "↑↓" ~ko:"이동" ~en:"Select" []

let nothing_chosen =
  let letters =
    List.map (fun letter -> Letter letter) [ "+"; "<"; ">"; "d"; "l"; "t"; "x" ]
  in
  let says_so key = (key, tell Models_words.choose_again) in
  [
    another_line;
    { hint = None; keys = List.map says_so (Enter :: letters) };
  ]
