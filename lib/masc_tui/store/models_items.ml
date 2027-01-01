open Masc_tui_core
open Masc_tui_protocol
open Wire_models
module Names = Set.Make (String)
module By_name = Map.Make (String)

type line =
  | Offered of { service : service; offer : offer }
  | Listed of { service : service; model : Wire_model_listing.model }
  | Written of { service : service; model : string }

let service_of = function
  | Offered { service; _ } | Listed { service; _ } | Written { service; _ } -> service

let model_of = function
  | Offered { offer; _ } -> offer.model
  | Listed { model; _ } -> model.model
  | Written { model; _ } -> model

let without_maker model =
  match String.rindex_opt model '/' with
  | None -> model
  | Some slash -> String.sub model (slash + 1) (String.length model - slash - 1)

type listing =
  | Asked of Wire_model_listing.request
  | Checking_settings of
      Wire_model_listing.request * (Wire_model_listing.model list, Say.t) result
  | Answered of Wire_model_listing.model list
  | Not_answered of Say.t

type listings = (string * listing) list

type item =
  | Line of line
  | More of { service : service; account : account; listing : listing option }

type need = Tools | Images of media_seat

type wanted =
  | Only of { service : string; model : string }
  | Any of {
      needs : need list;
      now : (string * string) option;
      leads : string option;
      calls : string list;
    }

(* {1 What a model can do} *)

(* Of images the catalog does not always know, and those models stay. *)
let meets (offer : offer) = function
  | Tools -> offer.takes_tools
  | Images Reads_images -> offer.takes_images <> Some false
  | Images Makes_images -> offer.makes_images <> Some false

(* A server does not always say what its model can do, and never whether it
   makes images. *)
let may_meet (model : Wire_model_listing.model) = function
  | Tools -> model.takes_tools <> Some false
  | Images Reads_images -> model.takes_images <> Some false
  | Images Makes_images -> true

(* {1 What servers said} *)

let answer_of (listings : listings) (account : account) =
  match List.assoc_opt account.name listings with
  | Some (Answered models) -> models
  | Some (Asked _ | Checking_settings _ | Not_answered _) | None -> []

(* What two accounts say of one model, as far as both let a call go: either of them
   can be the one that answers. *)
let both (one : Wire_model_listing.model) (other : Wire_model_listing.model) :
    Wire_model_listing.model =
  let able one other =
    match one, other with
    | Some false, _ | _, Some false -> Some false
    | Some true, Some true -> Some true
    | None, (Some true | None) | Some true, None -> None
  in
  {
    model = one.model;
    window =
      (match one.window, other.window with
      | Some one, Some other -> Some (Int.min one other)
      | Some _, None | None, (Some _ | None) -> None);
    takes_tools = able one.takes_tools other.takes_tools;
    takes_images = able one.takes_images other.takes_images;
    efforts =
      (match one.efforts, other.efforts with
      | Some ones, Some others ->
          Some (List.filter (fun effort -> List.mem effort others) ones)
      | Some [], None | None, Some [] -> Some []
      | Some _, None | None, (Some _ | None) -> None);
    thinking_switch = one.thinking_switch && other.thinking_switch;
  }

(* Each model once, in the place where it was said first. *)
let said listings (service : service) =
  let every = List.concat_map (answer_of listings) service.accounts in
  let add by_name (model : Wire_model_listing.model) =
    By_name.update model.model
      (fun said -> Some (Option.fold ~none:model ~some:(fun it -> both it model) said))
      by_name
  in
  let _, once =
    List.fold_left
      (fun (left, once) (model : Wire_model_listing.model) ->
        match By_name.find_opt model.model left with
        | Some said -> (By_name.remove model.model left, said :: once)
        | None -> (left, once))
      (List.fold_left add By_name.empty every, [])
      every
  in
  List.rev once

let is_named model (it : Wire_model_listing.model) = String.equal it.model model

let said_of listings line =
  List.find_opt (is_named (model_of line)) (said listings (service_of line))

let found_on listings = function
  | Offered _ | Written _ -> []
  | Listed { service; model } ->
      List.filter_map
        (fun (account : account) ->
          if List.exists (is_named model.model) (answer_of listings account) then
            Some account.name
          else None)
        service.accounts

(* Without those of the catalog. *)
let unknown ~known models =
  let known = Names.of_list known in
  List.filter
    (fun (model : Wire_model_listing.model) -> not (Names.mem model.model known))
    models

(* {1 The list} *)

let is_named_by ~query (service : service) model =
  Models_words.matches ~query [ service.label; service.name; model ]

(* [gpt] of [gpt-6.2-sol], [deepseek/deepseek] of [deepseek/deepseek-v4.1]. *)
let family model =
  match String.index_opt model '-' with
  | Some length -> String.sub model 0 length
  | None -> model

let likely (settings : Wire_models.t) ~calls ~query =
  match List.rev (Models_words.each_word query) with
  | [] -> []
  | typed :: _ ->
      let is_kin (offer : offer) = String.equal (family offer.model) (family typed) in
      let has_kin name (service : service) =
        String.equal service.name name && List.exists is_kin service.offers
      in
      List.filter (fun name -> List.exists (has_kin name) settings.services) calls

let any (settings : Wire_models.t) ~needs ~now ~leads ~calls listings ~query =
  let matches = is_named_by ~query in
  let is_now (service : service) model = now = Some (service.name, model) in
  let known (service : service) =
    List.map (fun (offer : offer) -> offer.model) service.offers
  in
  let has (service : service) model =
    List.mem model (known service)
    || Option.is_some (said_of listings (Written { service; model }))
  in
  (* What is called now stays, also when nobody offers it any more. *)
  let no_more_offered (service : service) =
    match now with
    | Some (name, model)
      when String.equal name service.name
           && (not (has service model))
           && matches service model ->
        [ Line (Written { service; model }) ]
    | Some _ | None -> []
  in
  let offered (service : service) =
    no_more_offered service
    @ List.filter_map
        (fun (offer : offer) ->
          if
            (is_now service offer.model || List.for_all (meets offer) needs)
            && matches service offer.model
          then Some (Line (Offered { service; offer }))
          else None)
        service.offers
  in
  let listed (service : service) =
    List.filter_map
      (fun (model : Wire_model_listing.model) ->
        if
          (is_now service model.model || List.for_all (may_meet model) needs)
          && matches service model.model
        then Some (Line (Listed { service; model }))
        else None)
      (unknown ~known:(known service) (said listings service))
  in
  let more (service : service) =
    List.filter_map
      (fun (account : account) ->
        if account.enabled && account.lists_models then
          Some (More { service; account; listing = List.assoc_opt account.name listings })
        else None)
      service.accounts
  in
  let written model service =
    if has service model || is_now service model then None
    else Some (Line (Written { service; model }))
  in
  let words = List.rev (Models_words.each_word query) in
  let typed service =
    match words with
    | [ model ] -> Option.to_list (written model service)
    | [] | _ :: _ :: _ -> []
  in
  (* Without a model like that, [codex gpt-7] says through which service it goes. In
     [codex 8192] nobody named a model. *)
  let typed_with_its_service (service : service) =
    match words with
    | model :: (_ :: _ as whose)
      when Option.is_none (Models_words.read_tokens model)
           && Models_words.matches ~query:(String.concat " " whose)
                [ service.label; service.name ] ->
        Option.to_list (written model service)
    | [] | _ :: _ -> []
  in
  let leading, others =
    List.partition (fun (service : service) -> leads = Some service.name) settings.services
  in
  let whole service = offered service @ listed service @ typed service @ more service in
  let known = List.concat_map offered others @ List.concat_map listed others in
  (* A model nobody lists most likely belongs to a service that is called there, and
     before the others to one that has models of that name. *)
  let near = likely settings ~calls ~query @ calls in
  let place (service : service) =
    Option.value ~default:(List.length near)
      (List.find_index (String.equal service.name) near)
  in
  let nearest = List.stable_sort (fun a b -> Int.compare (place a) (place b)) in
  let later = nearest others in
  List.concat_map whole leading
  @ known
  @ (if known = [] then List.concat_map typed_with_its_service (nearest settings.services)
     else [])
  @ List.concat_map more later @ List.concat_map typed later

let only (settings : Wire_models.t) ~service ~model =
  List.concat_map
    (fun (s : service) ->
      if String.equal s.name service then
        List.filter_map
          (fun (offer : offer) ->
            if String.equal offer.model model then Some (Line (Offered { service = s; offer }))
            else None)
          s.offers
      else [])
    settings.services

type unfit = { service : service; accounts : account list }

(* What the catalog knows of a model goes before what a server says of it. *)
let unfit (settings : Wire_models.t) wanted listings ~query =
  match wanted with
  | Only _ -> []
  | Any { needs; now; leads = _; calls = _ } ->
      let typed = String.trim query in
      let cannot (model : Wire_model_listing.model) =
        is_named typed model && not (List.for_all (may_meet model) needs)
      in
      let has_unfit (account : account) = List.exists cannot (answer_of listings account)
      and has_fit (account : account) =
        List.exists
          (fun model -> is_named typed model && not (cannot model))
          (answer_of listings account)
      in
      let of_service (service : service) =
        match
          List.find_opt (fun (o : offer) -> String.equal o.model typed) service.offers
        with
        | Some offer when List.for_all (meets offer) needs -> None
        | Some _ -> Some { service; accounts = [] }
        | None -> (
            match List.filter has_unfit service.accounts with
            | [] -> None
            | _ :: _ as accounts when List.exists has_fit service.accounts ->
                Some { service; accounts }
            | _ :: _ -> Some { service; accounts = [] })
      in
      List.filter
        (fun (service : service) -> now <> Some (service.name, typed))
        settings.services
      |> List.filter_map of_service

let items (settings : Wire_models.t) wanted listings ~query =
  match wanted with
  | Only { service; model } -> only settings ~service ~model
  | Any { needs; now; leads; calls } ->
      any settings ~needs ~now ~leads ~calls listings ~query
