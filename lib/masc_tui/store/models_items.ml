open Masc_tui_core
open Masc_tui_protocol
open Wire_models
module Names = Set.Make (String)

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

type listing =
  | Asked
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

let said (listings : listings) (service : service) =
  List.concat_map
    (fun (account : account) ->
      match List.assoc_opt account.name listings with
      | Some (Answered models) -> models
      | Some (Asked | Not_answered _) | None -> [])
    service.accounts

let said_of listings line =
  let is_it (model : Wire_model_listing.model) = String.equal model.model (model_of line) in
  List.find_opt is_it (said listings (service_of line))

(* Each model once, without those of the catalog. *)
let unknown ~known models =
  let _, unknown =
    List.fold_left
      (fun (names, unknown) (model : Wire_model_listing.model) ->
        if Names.mem model.model names then (names, unknown)
        else (Names.add model.model names, model :: unknown))
      (Names.of_list known, [])
      models
  in
  List.rev unknown

(* {1 The list} *)

let any (settings : Wire_models.t) ~needs ~now ~leads listings ~query =
  let matches (service : service) model =
    Models_words.matches ~query [ service.label; service.name; model ]
  in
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
  let typed service =
    match String.trim query with
    | "" -> []
    | model when String.contains model ' ' -> []
    | model -> Option.to_list (written model service)
  in
  let leading, others =
    List.partition (fun (service : service) -> leads = Some service.name) settings.services
  in
  let whole service = offered service @ listed service @ typed service @ more service in
  let every part = List.concat_map part others in
  List.concat_map whole leading
  @ every offered @ every listed @ every more @ every typed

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

(* What the catalog knows of a model goes before what a server says of it. *)
let unfit (settings : Wire_models.t) wanted listings ~query =
  match wanted with
  | Only _ -> []
  | Any { needs; now; leads = _ } ->
      let typed = String.trim query in
      let is_typed = String.equal typed in
      let cannot (service : service) =
        match List.find_opt (fun (offer : offer) -> is_typed offer.model) service.offers with
        | Some offer -> not (List.for_all (meets offer) needs)
        | None ->
            List.exists
              (fun (model : Wire_model_listing.model) ->
                is_typed model.model && not (List.for_all (may_meet model) needs))
              (said listings service)
      in
      List.filter
        (fun (service : service) -> now <> Some (service.name, typed) && cannot service)
        settings.services

let items (settings : Wire_models.t) wanted listings ~query =
  match wanted with
  | Only { service; model } -> only settings ~service ~model
  | Any { needs; now; leads } -> any settings ~needs ~now ~leads listings ~query
