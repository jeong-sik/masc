open Masc_tui_protocol
open Wire_models
open Models_binding

(* Nothing is asked any longer than somebody waits for it. *)
let and_stops (binding : Models_binding.t) =
  let stops (act : act) : act =
   fun t ->
    let t, requests = act t in
    (t, Models_request.Hang_up :: requests)
  in
  { binding with keys = List.map (fun (key, act) -> (key, stops act)) binding.keys }

(* {1 Whether an answer comes} *)

(* The list of models, on the one that suits the new account. When nobody knows a
   model of it, its server is asked at once. *)
let put_in settings (check : Models_check.t) (purpose : Models_choice.purpose) : act =
  let choice = Models_choice.start settings purpose in
  let opens choice = show (Models_panel.Model choice) in
  match check.since, check.about with
  | Connected { suggested; _ }, Account account -> (
      match Models_words.account_named settings account, suggested with
      | Some (service, _), Some suggested ->
          opens (Models_choice.suggest settings ~service:service.name suggested choice)
      | Some (service, { lists_models = true; _ }), None when check.lines = [] ->
          let choice = Models_choice.look_at settings ~service:service.name ~account choice in
          fun t ->
            ( Models_store.show (Model choice) t
            , [ Models_request.List_models { account } ] )
      | Some _, None | None, _ -> opens choice)
  | Connected _, (Order _ | Step _)
  | (Asked_for | Got_into), (Order _ | Step _ | Account _) ->
      opens choice

let next settings (check : Models_check.t) =
  match Models_check.follow_up settings check with
  | Nothing_left -> []
  | First_order ->
      [
        on ~key:Enter "Enter" ~ko:"첫 순서 만들기" ~en:"Make the first order"
          (put_in settings check (First_of None));
      ]
  | Into_order order ->
      [
        on ~key:Enter "Enter" ~ko:"순서에 넣기" ~en:"Put it in an order"
          (put_in settings check (Add (In_order order)));
      ]

(* Of the line the cursor is on. *)
let get_in settings check =
  match Models_check.current check with
  | Some line when Models_check.may_get_in line ->
      let named name =
        Option.map
          (fun (service, account) -> Models_connect_keys.again service account)
          (Models_words.account_named settings name)
      in
      Option.to_list (Option.bind (Models_check.account_of line) named)
  | Some _ | None -> []

(* What was saved or asked for since would go back instead of the connection. The
   window closes first, so that what is taken back is seen. *)
let take_back (store : Models_store.t) (check : Models_check.t) =
  match check.since, store.save.undo, Models_save.unsaved store.save with
  | Connected { saved_as; _ }, Some { again = false; left; _ }, []
    when String.equal left saved_as ->
      [
        on "u" ~ko:"연결 되돌리기" ~en:"Undo connecting it" (fun t ->
            Models_store.ask Take_back (Models_store.close t));
      ]
  | (Connected _ | Asked_for | Got_into), (Some _ | None), ([] | _ :: _) -> []

let once_more settings (check : Models_check.t) =
  match Models_check.specs settings check.since check.about with
  | [] -> []
  | _ :: _ ->
      [
        on "t" ~ko:"다시 불러 보기" ~en:"Try again"
          (Models_store.try_out check.since check.about);
      ]

let check store settings (check : Models_check.t) =
  let asks, closes =
    match check.progress with
    | Asking -> ([], close ~ko:"그만 묻고 닫기" ~en:"Stop and close")
    | Over | Broken _ -> (once_more settings check, close ~ko:"닫기" ~en:"Close")
  in
  List.concat
    [
      List.map and_stops (next settings check);
      asks;
      List.map and_stops (get_in settings check @ take_back store check @ [ closes ]);
    ]

(* {1 Disconnecting an account} *)

let disconnect ~account (cost : Models_panel.cost) =
  let take_out ~with_steps =
    Models_store.ask_from
      (Some (Disconnect { account; cost }))
      (Change (Set (Disconnect_account { account; with_steps })))
  in
  let keep = close ~ko:"그대로 두기" ~en:"Keep it" in
  match cost with
  | Not_asked ->
      [
        on ~key:Enter "Enter" ~ko:"연결 끊기" ~en:"Disconnect" (take_out ~with_steps:[]);
        keep;
      ]
  (* It opens by itself, so its key is one that nothing before it is answered with. *)
  | Steps { steps; cursor = _ } ->
      [
        on "y" ~ko:"칸도 지우고 연결 끊기" ~en:"Disconnect and remove the steps"
          (take_out ~with_steps:steps);
        keep;
      ]
  | Whole_orders _ -> [ close ~ko:"닫기" ~en:"Close" ]
