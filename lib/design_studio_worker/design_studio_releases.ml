module Address = Design_studio_address
module Bytes = Design_studio_bytes
module Drafts = Design_studio_drafts
module Laws = Design_records_laws
module Names = Design_studio_names
module Pieces = Design_studio_pieces
module Rounds = Design_studio_rounds
module Store = Design_studio_store
module Words = Design_studio_words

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

let last_of db design =
  Store.first db (select "WHERE design = ? ORDER BY releases.seq DESC LIMIT 1") [ Store.text design ] of_row

let newest db ~most = Store.rows db (select "ORDER BY releases.seq DESC LIMIT ?") [ Store.number most ] of_row

let newest_of_each db =
  Store.rows db (select "WHERE releases.seq IN (SELECT MAX(seq) FROM releases GROUP BY design) \
                         ORDER BY releases.seq DESC") [] of_row

let has_tar ?design db name =
  let where, fields = match design with
    | None -> "tar = ?", [ Store.text name ]
    | Some design -> "tar = ? AND design = ?", [ Store.text name; Store.text design ] in
  Result.map Option.is_some
    (Store.first db ("SELECT 1 FROM releases WHERE " ^ where ^ " LIMIT 1") fields (fun _ -> Ok ()))

(* -- The next one. -- *)

type plan = {
  version : Laws.version;
  kind : Laws.release_kind;
  chosen : Rounds.choice option;
  since : (t * Pieces.difference) option;
}

type next =
  | There_already of t
  | Goes_out of plan

let round_of chosen = Option.map (fun ({ round; _ } : Rounds.choice) -> round) chosen

let pieces kept (draft : Drafts.t) chosen =
  Result.map (Pieces.of_a_draft ~frames:draft.frames ~round:(round_of chosen)) (Words.get kept draft.words)

let released db kept (release : t) =
  let* draft = Drafts.find db ~design:release.design release.draft in
  match draft with
  | Some draft -> pieces kept draft release.chosen
  | None -> Error (Printf.sprintf "%s went out and is gone" (Address.draft release.design release.draft))

(* What the draft went out as before, however many others went out since. As the
   newest version it would take everybody back who has gone on. *)
let out_already db (draft : Drafts.t) chosen =
  let+ releases = of_design db draft.design in
  List.find_opt (fun (release : t) ->
      release.draft = draft.n && Option.equal Int.equal (round_of release.chosen) (round_of chosen)) releases

let after_the_last db names kept (draft : Drafts.t) chosen =
  let* now = pieces kept draft chosen in
  let* last = last_of db draft.design in
  let* before = match last with
    | None -> Ok None
    | Some last -> Result.map (fun pieces -> Some (last, pieces)) (released db kept last) in
  let* given_out = Names.last names draft.design in
  let kind = Laws.kind String.equal String.equal (Option.map snd before) now in
  match Laws.next given_out.Names.version kind, before with
  | Some version, _ ->
    Ok (Goes_out { version; kind; chosen;
                   since = Option.map (fun (last, pieces) -> last, Pieces.since pieces now) before })
  | None, Some (last, _) -> Ok (There_already last)
  (* The laws have a number for all that is not the same, and nothing is the same as no release. *)
  | None, None -> Error "the first release got no number"

let next db names kept (draft : Drafts.t) =
  let* chosen = Rounds.choice db ~design:draft.design draft.n in
  let* out = out_already db draft chosen in
  match out with
  | Some release -> Ok (There_already release)
  | None -> after_the_last db names kept draft chosen

(* As a draft does: the number is given out last. *)
let keep store names kept (draft : Drafts.t) (plan : plan) ~tar ~bytes ~note ~who ~now =
  Store.write store (fun db ->
      let* next = next db names kept draft in
      match next with
      | Goes_out { version; kind; chosen; since = _ } when version = plan.version && chosen = plan.chosen ->
        let* () = Store.add db
            "INSERT INTO releases(design, version, draft, kind, round, note, tar, bytes, who, at) \
             VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)"
            [ Store.text draft.design; Store.text (Address.version version); Store.number draft.n;
              Store.text (kind_text kind); Store.number_or_null (round_of chosen); Store.text note; Store.text tar;
              Store.number bytes; Store.text who; Store.real now ] in
        let* last = Names.last names draft.design in
        let+ () = Names.give_out names draft.design { last with version = Some version } in
        Some { design = draft.design; version; draft = draft.n; kind; chosen; note; tar; bytes; who; at = now }
      | Goes_out _ | There_already _ -> Ok None)
