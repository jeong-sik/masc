module Address = Design_studio_address
module Drafts = Design_studio_drafts
module Laws = Design_records_laws
module Names = Design_studio_names
module Pieces = Design_studio_pieces
module Rounds = Design_studio_rounds
module Store = Design_studio_store

open Result.Syntax

type t = {
  design : string;
  version : Laws.version;
  draft : int;
  kind : Laws.release_kind;
  chosen : Rounds.choice option;
  note : string;
  tar : string;
  bytes : int;
  who : string;
  at : float;
}

let address { design; version; _ } = Address.release design version

(* -- What stands in a row. -- *)

let kind_text = function
  | Laws.First -> "first"
  | Same -> "same"
  | Patch -> "patch"
  | Minor -> "minor"
  | Major -> "major"

let kind_of_text text =
  (* What is the same does not go out again. *)
  let kinds = List.map (fun kind -> kind_text kind, kind) [ Laws.First; Patch; Minor; Major ] in
  Option.to_result (List.assoc_opt text kinds) ~none:("a release cannot be " ^ text)

let chosen_at row =
  let* round = Store.number_or_null_at row 9 in
  match round with
  | None -> Ok None
  | Some round ->
    let* who = Store.text_or_null_at row 10 in
    let+ at = Store.real_at row 11 in
    Some { Rounds.round; who; at }

let of_row row =
  let* design = Store.text_at row 0 in
  let* version = Store.text_at row 1 in
  let* version = Option.to_result (Address.version_of_text version) ~none:(version ^ " is not a version") in
  let* draft = Store.number_at row 2 in
  let* kind = Store.text_at row 3 in
  let* kind = kind_of_text kind in
  let* note = Store.text_at row 4 in
  let* tar = Store.text_at row 5 in
  let* bytes = Store.number_at row 6 in
  let* who = Store.text_at row 7 in
  let* at = Store.real_at row 8 in
  let+ chosen = chosen_at row in
  { design; version; draft; kind; chosen; note; tar; bytes; who; at }

(* -- Reading them. -- *)

(* The answer to a round stays as it is, so its number is enough. *)
let select more =
  "SELECT design, version, releases.draft, kind, note, tar, bytes, releases.who, releases.at, round, picks.who, picks.at \
   FROM releases LEFT JOIN picks USING (design, round) " ^ more

let of_design db design =
  Store.rows db (select "WHERE design = ? ORDER BY releases.seq DESC") [ Store.text design ] of_row

let newest db ~most = Store.rows db (select "ORDER BY releases.seq DESC LIMIT ?") [ Store.number most ] of_row

let newest_of_each db =
  Store.rows db (select "WHERE releases.seq IN (SELECT MAX(seq) FROM releases GROUP BY design) \
                         ORDER BY releases.seq DESC") [] of_row

let has_tar db name =
  Result.map Option.is_some
    (Store.first db "SELECT 1 FROM releases WHERE tar = ? LIMIT 1" [ Store.text name ] (fun _ -> Ok ()))

(* -- The next one. -- *)

type standing = {
  chosen : Rounds.choice option;
  out_as : t option;
  last : (t * Drafts.t) option;
  given_out : Laws.version option;
}

type plan = {
  standing : standing;
  version : Laws.version;
  kind : Laws.release_kind;
  since : (t * Pieces.difference) option;
}

type next =
  | There_already of t
  | Goes_out of plan

let round_of chosen = Option.map (fun ({ round; _ } : Rounds.choice) -> round) chosen

let with_its_draft db (release : t) =
  let* draft = Drafts.find db ~design:release.design release.draft in
  match draft with
  | Some draft -> Ok (release, draft)
  | None -> Error (Printf.sprintf "%s went out and is gone" (Address.draft release.design release.draft))

let standing db names (draft : Drafts.t) =
  let* chosen = Rounds.choice db ~design:draft.design draft.n in
  let* releases = of_design db draft.design in
  let is_of_this (release : t) =
    release.draft = draft.n && Option.equal Int.equal (round_of release.chosen) (round_of chosen) in
  let* last = match releases with
    | [] -> Ok None
    | last :: _ -> Result.map Option.some (with_its_draft db last) in
  let+ given_out = Names.last names draft.design in
  { chosen; out_as = List.find_opt is_of_this releases; last; given_out = given_out.Names.version }

let next standing ~was ~now =
  let kind = Laws.kind String.equal String.equal (Option.map snd was) now in
  match Laws.next standing.given_out kind, was with
  | Some version, _ ->
    Ok (Goes_out { standing; version; kind;
                   since = Option.map (fun (last, pieces) -> last, Pieces.since pieces now) was })
  | None, Some (last, _) -> Ok (There_already last)
  (* The laws have a number for all that is not the same, and nothing is the same as no release. *)
  | None, None -> Error "the first release got no number"

(* As a draft does: the number is given out last. *)
let keep store names (draft : Drafts.t) ({ standing = before; version; kind; since = _ } : plan) ~tar ~bytes ~note
    ~who ~now =
  Store.write store (fun db ->
      let* standing = standing db names draft in
      if standing <> before then Ok None
      else
        let { chosen; _ } = before in
        let* () = Store.add db
            "INSERT INTO releases(design, version, draft, kind, round, note, tar, bytes, who, at) \
             VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)"
            [ Store.text draft.design; Store.text (Address.version version); Store.number draft.n;
              Store.text (kind_text kind); Store.number_or_null (round_of chosen); Store.text note; Store.text tar;
              Store.number bytes; Store.text who; Store.real now ] in
        let* last = Names.last names draft.design in
        let+ () = Names.give_out names draft.design { last with version = Some version } in
        Some { design = draft.design; version; draft = draft.n; kind; chosen; note; tar; bytes; who; at = now })
