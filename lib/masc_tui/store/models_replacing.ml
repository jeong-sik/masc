open Masc_tui_protocol
open Wire_models
open Wire_models_write

(* The accounts and the request values of a step are of its service. *)
let replaced (with_ : replacement) (was : spec) : spec =
  let put kept old = match kept with Keep -> old | Clear -> None | Put value -> Some value in
  let stays = String.equal with_.service was.service in
  {
    service = with_.service;
    model = with_.model;
    effort = put with_.effort was.effort;
    thinking = put with_.thinking was.thinking;
    accounts = (if stays then was.accounts else None);
    request = (if stays && not with_.drops_request then was.request else []);
  }

let each_once specs =
  List.fold_left
    (fun kept spec -> if List.exists (equal_spec spec) kept then kept else spec :: kept)
    [] specs

let made_one settings ~owners ~service ~model with_ =
  let gives_way (spec : spec) =
    String.equal spec.service service && String.equal spec.model model
  in
  let gone owner =
    match Models_edit.steps settings owner with
    | Error _ -> 0
    | Ok steps ->
        let after =
          List.map
            (fun (s : step) -> if gives_way s.spec then replaced with_ s.spec else s.spec)
            steps
        in
        List.length after - List.length (each_once after)
  in
  List.fold_left (fun sum owner -> sum + gone owner) 0 owners
