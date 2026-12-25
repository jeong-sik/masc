open Masc_tui_core

let kind = function
  | "panel" -> Some (Say.make ~ko:"패널" ~en:"panel")
  | "judges" -> Some (Say.make ~ko:"1차 판정" ~en:"initial judges")
  | "judge" -> Some (Say.make ~ko:"최종 판정" ~en:"final judge")
  | _ -> None

type seat = Known of { preset : string; kind : Say.t } | Unknown of string

(* The name of a preset can hold the separator too. *)
let seat named =
  match String.rindex_opt named '.' with
  | None | Some 0 -> Unknown named
  | Some dot -> (
      let preset = String.sub named 0 dot in
      match kind (String.sub named (dot + 1) (String.length named - dot - 1)) with
      | Some kind -> Known { preset; kind }
      | None -> Unknown named)

let seats named =
  let every = List.map seat named in
  let in_preset preset =
    List.filter_map
      (function
        | Known seat when String.equal seat.preset preset -> Some seat.kind
        | Known _ | Unknown _ -> None)
      every
  in
  let add presets = function
    | Known { preset; _ } when not (List.mem preset presets) -> presets @ [ preset ]
    | Known _ | Unknown _ -> presets
  in
  let together preset =
    let kinds = in_preset preset in
    let all of_kind between = String.concat between (List.map of_kind kinds) in
    Say.make
      ~ko:(Printf.sprintf "패널 심의 「%s」(%s)" preset (all (fun (k : Say.t) -> k.ko) ", "))
      ~en:
        (Printf.sprintf "panel deliberation “%s” (%s)" preset
           (all (fun (k : Say.t) -> k.en) ", "))
  in
  let unknown =
    List.filter_map
      (function
        | Unknown named ->
            Some (Say.make ~ko:("패널 심의 " ^ named) ~en:("panel deliberation " ^ named))
        | Known _ -> None)
      every
  in
  Say.concat ~sep:", "
    (List.map together (List.fold_left add [] every) @ unknown)
