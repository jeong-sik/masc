module L = Radio_recording_laws

(* ------------------------------------------------------------------ *)
(* ISRC                                                               *)
(* ------------------------------------------------------------------ *)

type isrc = string

let is_ascii_space = function
  | ' ' | '\t' | '\n' | '\r' | '\011' | '\012' -> true
  | _ -> false

let trim_ascii_spaces s =
  let n = String.length s in
  let i = ref 0 in
  while !i < n && is_ascii_space s.[!i] do
    incr i
  done;
  let j = ref n in
  while !j > !i && is_ascii_space s.[!j - 1] do
    decr j
  done;
  if !i = 0 && !j = n then s else String.sub s !i (!j - !i)

let ascii_upper_char = function
  | 'a' .. 'z' as c -> Char.chr (Char.code c - 32)
  | c -> c

let is_ascii_upper_alnum = function
  | 'A' .. 'Z' | '0' .. '9' -> true
  | _ -> false

let isrc_of_string raw =
  let trimmed = trim_ascii_spaces raw in
  let len = String.length trimmed in
  let buf = Buffer.create len in
  for i = 0 to len - 1 do
    let c = trimmed.[i] in
    if not (Char.equal c '-') then Buffer.add_char buf (ascii_upper_char c)
  done;
  let cleaned = Buffer.contents buf in
  if String.length cleaned = 12 && String.for_all is_ascii_upper_alnum cleaned then
    Some cleaned
  else None

let isrc_to_string t = t

(* ------------------------------------------------------------------ *)
(* Closed algebraic sums                                              *)
(* ------------------------------------------------------------------ *)

type source_kind = L.source_kind =
  | Apple_music
  | Spotify
  | Youtube
  | Soundcloud
  | Local
  | Vault
[@@deriving enumerate]

type edition_marker =
  | Live
  | Unplugged
  | Cover
  | Karaoke
  | Remix
  | Acoustic
  | Instrumental
  | Tempo_shifted
[@@deriving enumerate]

type match_tier = L.match_tier =
  | Tier_isrc
  | Tier_1
  | Tier_swapped
  | Tier_2
[@@deriving enumerate]

type artist_evidence = L.artist_evidence =
  | AE_primary_artist
  | AE_cross_script_channel_alias
  | AE_swapped_youtube_credit
[@@deriving enumerate]

type title_evidence = L.title_evidence =
  | TE_isrc_verified
  | TE_exact_normalized
  | TE_core_title
  | TE_bilingual_inner
  | TE_extended_tail_exact
  | TE_extended_tail_edition_core
[@@deriving enumerate]

type rejection_reason = L.rejection_reason =
  | RR_derivative_only_reference
  | RR_unmeasured_reference_duration
  | RR_excluded_candidate
  | RR_not_playable
  | RR_unmeasured_candidate_duration
  | RR_isrc_mismatch
  | RR_duration_exceeded
  | RR_edition_incompatible
  | RR_artist_mismatch
  | RR_title_mismatch
[@@deriving enumerate]

type pair_choice = L.pair_choice =
  | PC_both
  | PC_first
  | PC_second
[@@deriving enumerate]

let source_kind_name = function
  | Apple_music -> "apple_music"
  | Spotify -> "spotify"
  | Youtube -> "youtube"
  | Soundcloud -> "soundcloud"
  | Local -> "local"
  | Vault -> "vault"

let edition_marker_name = function
  | Live -> "live"
  | Unplugged -> "unplugged"
  | Cover -> "cover"
  | Karaoke -> "karaoke"
  | Remix -> "remix"
  | Acoustic -> "acoustic"
  | Instrumental -> "instrumental"
  | Tempo_shifted -> "tempo_shifted"

let match_tier_name = function
  | Tier_isrc -> "tier_isrc"
  | Tier_1 -> "tier_1"
  | Tier_swapped -> "tier_swapped"
  | Tier_2 -> "tier_2"

let artist_evidence_name = function
  | AE_primary_artist -> "primary_artist"
  | AE_cross_script_channel_alias -> "cross_script_channel_alias"
  | AE_swapped_youtube_credit -> "swapped_youtube_credit"

let title_evidence_name = function
  | TE_isrc_verified -> "isrc_verified"
  | TE_exact_normalized -> "exact_normalized"
  | TE_core_title -> "core_title"
  | TE_bilingual_inner -> "bilingual_inner"
  | TE_extended_tail_exact -> "extended_tail_exact"
  | TE_extended_tail_edition_core -> "extended_tail_edition_core"

let rejection_reason_name = function
  | RR_derivative_only_reference -> "derivative_only_reference"
  | RR_unmeasured_reference_duration -> "unmeasured_reference_duration"
  | RR_excluded_candidate -> "excluded_candidate"
  | RR_not_playable -> "not_playable"
  | RR_unmeasured_candidate_duration -> "unmeasured_candidate_duration"
  | RR_isrc_mismatch -> "isrc_mismatch"
  | RR_duration_exceeded -> "duration_exceeded"
  | RR_edition_incompatible -> "edition_incompatible"
  | RR_artist_mismatch -> "artist_mismatch"
  | RR_title_mismatch -> "title_mismatch"

let pair_choice_name = function
  | PC_both -> "both"
  | PC_first -> "first"
  | PC_second -> "second"

let source_kind_of_name s =
  List.find_opt (fun x -> String.equal (source_kind_name x) s) all_of_source_kind

(* ------------------------------------------------------------------ *)
(* Domain records                                                     *)
(* ------------------------------------------------------------------ *)

type reference_track = {
  source : source_kind;
  artist : string;
  title : string;
  channel : string option;
  duration_s : int;
  isrc : isrc option;
}

type candidate_track = {
  id : string;
  artist : string;
  title : string;
  raw_title : string option;
  channel : string option;
  duration_s : int;
  isrc : isrc option;
  playable : bool;
}

type search_plan = {
  effective_artist : string;
  effective_title : string;
  channel_alias : string option;
  swapped_credit : (string * string) option;
  queries : string list;
  us_bridge_query : string option;
}

type match_record = {
  candidate_id : string;
  tier : match_tier;
  rank : int;
  duration_delta_s : int;
  artist_evidence : artist_evidence;
  title_evidence : title_evidence;
  isrc : isrc option;
}

type evaluation =
  | Accepted of match_record
  | Rejected of { candidate_id : string; reason : rejection_reason }

type selection_result = {
  winner : match_record option;
  evaluations : evaluation list;
}

(* ------------------------------------------------------------------ *)
(* Characters                                                         *)
(* ------------------------------------------------------------------ *)

let is_blank u =
  let c = Uchar.to_int u in
  Uucp.White.is_white_space u || (c >= 0x1c && c <= 0x1f)

let kind u : L.kind =
  if is_blank u then K_blank
  else
    match Uucp.Gc.general_category u with
    | `Lu | `Ll | `Lt | `Lm | `Lo | `Nd | `Nl | `No | `Pc -> K_letters
    | `Cc | `Cf | `Cn | `Co | `Cs | `Mc | `Me | `Mn | `Pd | `Pe | `Pf
    | `Pi | `Po | `Ps | `Sc | `Sk | `Sm | `So | `Zl | `Zp | `Zs -> K_sign

let script u : L.script_class =
  let c = Uchar.to_int u in
  if c <= 0x7F then SC_ascii_only
  else if
    (c >= 0x3040 && c <= 0x30FF)
    || (c >= 0x3400 && c <= 0x4DBF)
    || (c >= 0x4E00 && c <= 0x9FFF)
    || (c >= 0xAC00 && c <= 0xD7AF)
  then SC_cjk_hangul
  else SC_other

let folded u =
  let buf = Buffer.create 4 in
  (match Uucp.Case.Fold.fold u with
   | `Self -> Buffer.add_utf_8_uchar buf u
   | `Uchars us -> List.iter (Buffer.add_utf_8_uchar buf) us);
  Buffer.contents buf

let characters s =
  let rec from i =
    if i >= String.length s then []
    else
      let d = String.get_utf_8_uchar s i in
      let u = Uchar.utf_decode_uchar d in
      let next = i + Uchar.utf_decode_length d in
      { L.p_raw = String.sub s i (next - i);
        p_folded = folded u;
        p_kind = kind u;
        p_script = script u }
      :: from next
  in
  from 0

let text s = L.pieces (characters s)

let normal s =
  Uunf_string.normalize_utf_8 `NFKC s
  |> characters
  |> List.map (fun (c : L.piece) -> c.p_folded)
  |> String.concat ""
  |> characters

(* ------------------------------------------------------------------ *)
(* Questions to the laws                                              *)
(* ------------------------------------------------------------------ *)

let reference (r : reference_track) : L.reference =
  { r_source = r.source;
    r_artist = text r.artist;
    r_title = text r.title;
    r_channel = Option.map text r.channel;
    r_seconds = r.duration_s;
    r_isrc = r.isrc }

let candidate rank (c : candidate_track) : L.candidate =
  { c_rank = rank;
    c_id = c.id;
    c_artist = text c.artist;
    c_title = text c.title;
    c_full_title = Option.map text c.raw_title;
    c_channel = Option.map text c.channel;
    c_seconds = c.duration_s;
    c_isrc = c.isrc;
    c_playable = c.playable }

let derive_search_plan r =
  match L.plan_for normal (reference r) with
  | Refused reason -> Error reason
  | Planned p ->
      Ok
        { effective_artist = L.show p.pl_artist;
          effective_title = L.show p.pl_title;
          channel_alias = Option.map L.show p.pl_channel;
          swapped_credit = Option.map (fun (a, t) -> (L.show a, L.show t)) p.pl_swapped;
          queries = List.map L.show p.pl_queries;
          us_bridge_query = Option.map L.show p.pl_storefront_query }

let select_best r ~excluded_ids ~preferred_isrc candidates =
  (* A rank is the place of an id among the ids. Equal ids keep their order. *)
  let by_id =
    List.mapi (fun place c -> (place, c)) candidates
    |> List.stable_sort (fun (_, (a : candidate_track)) (_, (b : candidate_track)) ->
           String.compare a.id b.id)
  in
  let ranks = Array.make (List.length candidates) 0 in
  List.iteri (fun rank (place, _) -> ranks.(place) <- rank) by_id;
  let of_rank = Array.of_list (List.map snd by_id) in
  let match_record (v : L.accepted_verdict) =
    let c = of_rank.(v.av_id_rank) in
    { candidate_id = c.id;
      tier = v.av_tier;
      rank = v.av_rank;
      duration_delta_s = v.av_duration_delta_s;
      artist_evidence = v.av_artist_evidence;
      title_evidence = v.av_title_evidence;
      isrc = c.isrc }
  in
  let winner, evaluations =
    L.choose_recording normal (reference r) excluded_ids preferred_isrc
      (List.mapi (fun place c -> candidate ranks.(place) c) candidates)
  in
  { winner = Option.map match_record winner;
    evaluations =
      List.map
        (function
          | L.EV_accepted v -> Accepted (match_record v)
          | L.EV_rejected (rank, reason) ->
              Rejected { candidate_id = of_rank.(rank).id; reason })
        evaluations }

let settle_pair ~duration_s first second =
  L.settle_services duration_s (candidate 0 first) (candidate 1 second)
