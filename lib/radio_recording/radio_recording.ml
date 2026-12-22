(* Pure OCaml 5.5 radio recording normalization, search planning, and
   cross-service match selection. Linear-time Unicode scanners only: no Str,
   no regex backtracking. All decision logic delegates directly to the
   Rocq-proved module [Radio_recording_laws]. *)

module L = Radio_recording_laws

(* ------------------------------------------------------------------ *)
(* Smart constructors                                                 *)
(* ------------------------------------------------------------------ *)

type isrc = string
type storefront = string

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

let ascii_lower_char = function
  | 'A' .. 'Z' as c -> Char.chr (Char.code c + 32)
  | c -> c

let is_ascii_upper_alnum = function
  | 'A' .. 'Z' | '0' .. '9' -> true
  | _ -> false

let is_ascii_letter = function
  | 'a' .. 'z' | 'A' .. 'Z' -> true
  | _ -> false

let is_ascii_digit = function
  | '0' .. '9' -> true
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
let equal_isrc a b = String.equal a b

let storefront_of_string raw =
  let trimmed = trim_ascii_spaces raw in
  if String.length trimmed = 2 && String.for_all is_ascii_letter trimmed then
    let buf = Bytes.create 2 in
    Bytes.set buf 0 (ascii_lower_char trimmed.[0]);
    Bytes.set buf 1 (ascii_lower_char trimmed.[1]);
    Some (Bytes.to_string buf)
  else None

let storefront_to_string t = t

let is_valid_apple_song_id song_id =
  let n = String.length song_id in
  if n < 1 || n > 20 then false
  else
    match song_id.[0] with
    | '1' .. '9' -> String.for_all is_ascii_digit song_id
    | _ -> false

let apple_song_url sf ~song_id =
  if is_valid_apple_song_id song_id then
    Some ("https://music.apple.com/" ^ sf ^ "/song/" ^ song_id)
  else None

let apple_embed_url sf ~song_id =
  if is_valid_apple_song_id song_id then
    Some ("https://embed.music.apple.com/" ^ sf ^ "/song/" ^ song_id)
  else None

(* ------------------------------------------------------------------ *)
(* Closed algebraic sums                                              *)
(* ------------------------------------------------------------------ *)

type source_kind =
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

type artist_evidence =
  | Primary_artist
  | Cross_script_channel_alias
  | Swapped_youtube_credit
[@@deriving enumerate]

type title_evidence =
  | Isrc_verified
  | Exact_normalized
  | Core_title
  | Bilingual_inner
  | Extended_tail_exact
  | Extended_tail_edition_core
[@@deriving enumerate]

type rejection_reason =
  | Derivative_only_reference
  | Unmeasured_reference_duration
  | Excluded_candidate
  | Not_playable
  | Unmeasured_candidate_duration
  | Isrc_mismatch
  | Duration_exceeded
  | Edition_incompatible
  | Artist_mismatch
  | Title_mismatch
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
  | Primary_artist -> "primary_artist"
  | Cross_script_channel_alias -> "cross_script_channel_alias"
  | Swapped_youtube_credit -> "swapped_youtube_credit"

let title_evidence_name = function
  | Isrc_verified -> "isrc_verified"
  | Exact_normalized -> "exact_normalized"
  | Core_title -> "core_title"
  | Bilingual_inner -> "bilingual_inner"
  | Extended_tail_exact -> "extended_tail_exact"
  | Extended_tail_edition_core -> "extended_tail_edition_core"

let rejection_reason_name = function
  | Derivative_only_reference -> "derivative_only_reference"
  | Unmeasured_reference_duration -> "unmeasured_reference_duration"
  | Excluded_candidate -> "excluded_candidate"
  | Not_playable -> "not_playable"
  | Unmeasured_candidate_duration -> "unmeasured_candidate_duration"
  | Isrc_mismatch -> "isrc_mismatch"
  | Duration_exceeded -> "duration_exceeded"
  | Edition_incompatible -> "edition_incompatible"
  | Artist_mismatch -> "artist_mismatch"
  | Title_mismatch -> "title_mismatch"

let pair_choice_name = function
  | PC_both -> "both"
  | PC_first -> "first"
  | PC_second -> "second"

let of_name name all s = List.find_opt (fun x -> String.equal (name x) s) all
let source_kind_of_name s = of_name source_kind_name all_of_source_kind s
let edition_marker_of_name s = of_name edition_marker_name all_of_edition_marker s
let match_tier_of_name s = of_name match_tier_name all_of_match_tier s
let artist_evidence_of_name s = of_name artist_evidence_name all_of_artist_evidence s
let title_evidence_of_name s = of_name title_evidence_name all_of_title_evidence s
let rejection_reason_of_name s = of_name rejection_reason_name all_of_rejection_reason s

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
(* O(n) Unicode scalar primitives                                     *)
(* ------------------------------------------------------------------ *)

let is_unicode_space u =
  let c = Uchar.to_int u in
  Uucp.White.is_white_space u || (c >= 0x1c && c <= 0x1f)

let is_word_scalar u =
  match Uucp.Gc.general_category u with
  | `Lu | `Ll | `Lt | `Lm | `Lo | `Nd | `Nl | `No | `Pc -> true
  | `Cc | `Cf | `Cn | `Co | `Cs | `Mc | `Me | `Mn | `Pd | `Pe | `Pf
  | `Pi | `Po | `Ps | `Sc | `Sk | `Sm | `So | `Zl | `Zp | `Zs -> false

let is_alnum_or_underscore u =
  Uchar.to_int u = Char.code '_'
  ||
  match Uucp.Gc.general_category u with
  | `Lu | `Ll | `Lt | `Lm | `Lo | `Nd | `Nl | `No -> true
  | `Cc | `Cf | `Cn | `Co | `Cs | `Mc | `Me | `Mn | `Pc | `Pd | `Pe | `Pf
  | `Pi | `Po | `Ps | `Sc | `Sk | `Sm | `So | `Zl | `Zp | `Zs -> false

let is_cjk_or_hangul_scalar u =
  let c = Uchar.to_int u in
  (c >= 0x3040 && c <= 0x30FF)
  || (c >= 0x3400 && c <= 0x4DBF)
  || (c >= 0x4E00 && c <= 0x9FFF)
  || (c >= 0xAC00 && c <= 0xD7AF)

let is_ascii_digit_scalar u =
  let c = Uchar.to_int u in
  c >= Char.code '0' && c <= Char.code '9'

let uchar_is_char u c = Uchar.to_int u = Char.code c

let uchar_is_dash u =
  let c = Uchar.to_int u in
  c = Char.code '-' || c = 0x2013 || c = 0x2014

let uchar_is_opener u =
  let c = Uchar.to_int u in
  c = Char.code '(' || c = Char.code '[' || c = Char.code '{'

let uchar_is_closer u =
  let c = Uchar.to_int u in
  c = Char.code ')' || c = Char.code ']' || c = Char.code '}'

let matching_closer = function
  | '(' -> Some ')'
  | '[' -> Some ']'
  | '{' -> Some '}'
  | _ -> None

type span = {
  b_start : int;
  b_end : int;
  u : Uchar.t;
}

let decode_spans s =
  let len = String.length s in
  let rec loop i acc =
    if i >= len then Array.of_list (List.rev acc)
    else
      let d = String.get_utf_8_uchar s i in
      let step = Uchar.utf_decode_length d in
      let u = Uchar.utf_decode_uchar d in
      loop (i + step) ({ b_start = i; b_end = i + step; u } :: acc)
  in
  loop 0 []

let decode_uchars s =
  let len = String.length s in
  let rec loop i acc =
    if i >= len then Array.of_list (List.rev acc)
    else
      let d = String.get_utf_8_uchar s i in
      let step = Uchar.utf_decode_length d in
      loop (i + step) (Uchar.utf_decode_uchar d :: acc)
  in
  loop 0 []

let casefold_utf8 s =
  let len = String.length s in
  let buf = Buffer.create len in
  let rec loop i =
    if i >= len then Buffer.contents buf
    else
      let d = String.get_utf_8_uchar s i in
      let u = Uchar.utf_decode_uchar d in
      (match Uucp.Case.Fold.fold u with
       | `Self -> Buffer.add_utf_8_uchar buf u
       | `Uchars us -> List.iter (Buffer.add_utf_8_uchar buf) us);
      loop (i + Uchar.utf_decode_length d)
  in
  loop 0

let nfkc_casefold s = casefold_utf8 (Uunf_string.normalize_utf_8 `NFKC s)

let trim_unicode s =
  let len = String.length s in
  let rec find_start i =
    if i >= len then len
    else
      let d = String.get_utf_8_uchar s i in
      let u = Uchar.utf_decode_uchar d in
      if is_unicode_space u then find_start (i + Uchar.utf_decode_length d) else i
  in
  let start = find_start 0 in
  if start = len then ""
  else
    let rec find_end i last_end =
      if i >= len then last_end
      else
        let d = String.get_utf_8_uchar s i in
        let next = i + Uchar.utf_decode_length d in
        let u = Uchar.utf_decode_uchar d in
        if is_unicode_space u then find_end next last_end else find_end next next
    in
    let stop = find_end start start in
    if start = 0 && stop = len then s else String.sub s start (stop - start)

let collapse_spaces s =
  let len = String.length s in
  let buf = Buffer.create len in
  let rec loop i has_out pending_space =
    if i >= len then Buffer.contents buf
    else
      let d = String.get_utf_8_uchar s i in
      let step = Uchar.utf_decode_length d in
      let u = Uchar.utf_decode_uchar d in
      if is_unicode_space u then loop (i + step) has_out has_out
      else (
        if pending_space then Buffer.add_char buf ' ';
        Buffer.add_substring buf s i step;
        loop (i + step) true false)
  in
  loop 0 false false

let query_fold_key s = collapse_spaces (casefold_utf8 s)

let has_cjk_or_hangul s =
  let len = String.length s in
  let rec loop i =
    if i >= len then false
    else
      let d = String.get_utf_8_uchar s i in
      if is_cjk_or_hangul_scalar (Uchar.utf_decode_uchar d) then true
      else loop (i + Uchar.utf_decode_length d)
  in
  loop 0

let is_ascii_string s = String.for_all (fun c -> Char.code c <= 0x7F) s

let norm_key text =
  let folded = nfkc_casefold text in
  let len = String.length folded in
  let buf = Buffer.create len in
  let rec loop i has_out pending_space =
    if i >= len then Buffer.contents buf
    else
      let d = String.get_utf_8_uchar folded i in
      let step = Uchar.utf_decode_length d in
      let u = Uchar.utf_decode_uchar d in
      if is_word_scalar u then (
        if pending_space then Buffer.add_char buf ' ';
        Buffer.add_utf_8_uchar buf u;
        loop (i + step) true false)
      else loop (i + step) has_out has_out
  in
  loop 0 false false

let script_class_of_norm s =
  if String.equal s "" then L.SC_empty
  else if has_cjk_or_hangul s then L.SC_cjk_hangul
  else if is_ascii_string s then L.SC_ascii_only
  else L.SC_other

let is_cross_script_alias ~primary ~alias =
  let p_norm = norm_key primary in
  let a_norm = norm_key alias in
  L.cross_script_pair
    (not (String.equal p_norm a_norm))
    (script_class_of_norm p_norm)
    (script_class_of_norm a_norm)

(* ------------------------------------------------------------------ *)
(* Token / scalar-slice matching helpers                              *)
(* ------------------------------------------------------------------ *)

let uchars_match_ascii arr pos word =
  let wlen = String.length word in
  let n = Array.length arr in
  if pos < 0 || pos + wlen > n then false
  else
    let rec loop k =
      if k = wlen then true
      else if uchar_is_char arr.(pos + k) word.[k] then loop (k + 1)
      else false
    in
    loop 0

let uchars_match_lit arr pos lit_arr =
  let llen = Array.length lit_arr in
  let n = Array.length arr in
  if pos < 0 || pos + llen > n then false
  else
    let rec loop k =
      if k = llen then true
      else if Uchar.equal arr.(pos + k) lit_arr.(k) then loop (k + 1)
      else false
    in
    loop 0

let has_word_boundary_before arr pos =
  pos = 0 || not (is_word_scalar arr.(pos - 1))

let has_word_boundary_after arr pos =
  pos >= Array.length arr || not (is_word_scalar arr.(pos))

let skip_spaces_arr arr pos =
  let n = Array.length arr in
  let i = ref pos in
  while !i < n && is_unicode_space arr.(!i) do
    incr i
  done;
  !i

let is_four_digits arr pos =
  pos + 4 <= Array.length arr
  && is_ascii_digit_scalar arr.(pos)
  && is_ascii_digit_scalar arr.(pos + 1)
  && is_ascii_digit_scalar arr.(pos + 2)
  && is_ascii_digit_scalar arr.(pos + 3)

(* Match one ASCII keyword token followed by a non-word boundary (or end). *)
let consume_ascii_word arr pos stop word =
  let wlen = String.length word in
  if pos + wlen > stop then None
  else if not (uchars_match_ascii arr pos word) then None
  else
    let next = pos + wlen in
    if next = stop || not (is_word_scalar arr.(next)) then Some next else None

let consume_ws_in_range arr pos stop =
  let i = ref pos in
  while !i < stop && is_unicode_space arr.(!i) do
    incr i
  done;
  if !i > pos then Some !i else None

let skip_ws_in_range arr pos stop =
  let i = ref pos in
  while !i < stop && is_unicode_space arr.(!i) do
    incr i
  done;
  !i

let has_non_space arr pos stop =
  let rec loop i =
    if i >= stop then false
    else if is_unicode_space arr.(i) then loop (i + 1)
    else true
  in
  loop pos

let consume_mv arr pos stop =
  if pos + 2 <= stop && uchar_is_char arr.(pos) 'm' && uchar_is_char arr.(pos + 1) 'v' then
    Some (pos + 2)
  else if
    pos + 3 <= stop
    && uchar_is_char arr.(pos) 'm'
    && uchar_is_char arr.(pos + 1) '/'
    && uchar_is_char arr.(pos + 2) 'v'
  then Some (pos + 3)
  else None

(* Trim whitespace bounds inside arr.[raw_pos..raw_stop-1]. *)
let trim_slice_bounds arr raw_pos raw_stop =
  let pos = skip_ws_in_range arr raw_pos raw_stop in
  let stop =
    let j = ref raw_stop in
    while !j > pos && is_unicode_space arr.(!j - 1) do
      decr j
    done;
    !j
  in
  (pos, stop)

(* Shared matcher for the 5 qualifier families used in both noise brackets
   and trailing dash qualifiers. *)
let is_shared_qualifier_slice ~allow_empty_mtv_in arr pos stop =
  (* (?:\d{4}\s+)?remaster(?:ed)?(?:\s+\d{4})? *)
  let match_remaster () =
    let p0 =
      if is_four_digits arr pos then
        match consume_ws_in_range arr (pos + 4) stop with
        | Some p -> p
        | None -> pos
      else pos
    in
    let after_kw =
      match consume_ascii_word arr p0 stop "remastered" with
      | Some p -> Some p
      | None -> consume_ascii_word arr p0 stop "remaster"
    in
    match after_kw with
    | None -> false
    | Some p1 ->
        p1 = stop
        || (match consume_ws_in_range arr p1 stop with
            | Some p2 -> is_four_digits arr p2 && p2 + 4 = stop
            | None -> false)
  in
  (* (?:theme\s+)?from\s+.+ *)
  let match_from () =
    let p0 =
      match consume_ascii_word arr pos stop "theme" with
      | Some p -> (
          match consume_ws_in_range arr p stop with
          | Some p' -> p'
          | None -> pos)
      | None -> pos
    in
    match consume_ascii_word arr p0 stop "from" with
    | None -> false
    | Some p1 -> (
        match consume_ws_in_range arr p1 stop with
        | Some p2 -> has_non_space arr p2 stop
        | None -> false)
  in
  (* original (optional 12-inch, album, or single) mix or version *)
  let match_original () =
    match consume_ascii_word arr pos stop "original" with
    | None -> false
    | Some p0 -> (
        match consume_ws_in_range arr p0 stop with
        | None -> false
        | Some p1 ->
            let check_kind p =
              consume_ascii_word arr p stop "mix" = Some stop
              || consume_ascii_word arr p stop "version" = Some stop
            in
            if check_kind p1 then true
            else
              let after_mid =
                if p1 + 2 <= stop && uchars_match_ascii arr p1 "12" then
                  let p2 = p1 + 2 in
                  if p2 < stop then
                    let c = Uchar.to_int arr.(p2) in
                    if c = Char.code '"' || c = 0x201D || c = Char.code '\'' then
                      Some (p2 + 1)
                    else Some p2
                  else Some p2
                else
                  match consume_ascii_word arr p1 stop "album" with
                  | Some p -> Some p
                  | None -> consume_ascii_word arr p1 stop "single"
              in
              match after_mid with
              | None -> false
              | Some p2 -> (
                  match consume_ws_in_range arr p2 stop with
                  | Some p3 -> check_kind p3
                  | None -> false))
  in
  (* (?:album|single|radio)\s+version(?:\s*/\s*(?:mono|stereo))? *)
  let match_version () =
    let after_kind =
      match consume_ascii_word arr pos stop "album" with
      | Some p -> Some p
      | None -> (
          match consume_ascii_word arr pos stop "single" with
          | Some p -> Some p
          | None -> consume_ascii_word arr pos stop "radio")
    in
    match after_kind with
    | None -> false
    | Some p0 -> (
        match consume_ws_in_range arr p0 stop with
        | None -> false
        | Some p1 -> (
            match consume_ascii_word arr p1 stop "version" with
            | None -> false
            | Some p2 ->
                if p2 = stop then true
                else
                  let p3 = skip_ws_in_range arr p2 stop in
                  if p3 < stop && uchar_is_char arr.(p3) '/' then
                    let p4 = skip_ws_in_range arr (p3 + 1) stop in
                    consume_ascii_word arr p4 stop "mono" = Some stop
                    || consume_ascii_word arr p4 stop "stereo" = Some stop
                  else false))
  in
  (* mtv\s+unplugged(?:\s+in\s+...)? *)
  let match_mtv_unplugged () =
    match consume_ascii_word arr pos stop "mtv" with
    | None -> false
    | Some p0 -> (
        match consume_ws_in_range arr p0 stop with
        | None -> false
        | Some p1 -> (
            match consume_ascii_word arr p1 stop "unplugged" with
            | None -> false
            | Some p2 ->
                p2 = stop
                || (match consume_ws_in_range arr p2 stop with
                    | None -> false
                    | Some p3 -> (
                        match consume_ascii_word arr p3 stop "in" with
                        | None -> false
                        | Some p4 -> (
                            match consume_ws_in_range arr p4 stop with
                            | None -> false
                            | Some p5 -> allow_empty_mtv_in || has_non_space arr p5 stop)))))
  in
  match_remaster () || match_from () || match_original () || match_version ()
  || match_mtv_unplugged ()

(* Exact match of a noise phrase inside arr.[pos..stop-1]. *)
let is_noise_phrase_slice arr raw_pos raw_stop =
  let pos, stop = trim_slice_bounds arr raw_pos raw_stop in
  if pos >= stop then false
  else
    (* 1. official (...) *)
    let match_official () =
      match consume_ascii_word arr pos stop "official" with
      | None -> false
      | Some after ->
          if after = stop then true
          else
            match consume_ws_in_range arr after stop with
            | None -> false
            | Some p -> (
                match consume_ascii_word arr p stop "music" with
                | Some p1 -> (
                    match consume_ws_in_range arr p1 stop with
                    | Some p2 -> consume_ascii_word arr p2 stop "video" = Some stop
                    | None -> false)
                | None -> (
                    match consume_ascii_word arr p stop "video" with
                    | Some p1 -> p1 = stop
                    | None -> (
                        match consume_ascii_word arr p stop "audio" with
                        | Some p1 -> p1 = stop
                        | None -> (
                            match consume_ascii_word arr p stop "lyric" with
                            | Some p1 ->
                                p1 = stop
                                || (match consume_ws_in_range arr p1 stop with
                                    | Some p2 -> consume_ascii_word arr p2 stop "video" = Some stop
                                    | None -> false)
                            | None -> (
                                match consume_ascii_word arr p stop "visualizer" with
                                | Some p1 -> p1 = stop
                                | None -> consume_mv arr p stop = Some stop)))))
    in
    (* 2. mv | m/v | audio | lyric(s) | lyric video | visualizer | hd | hq | 4k | mixed *)
    let match_simple () =
      consume_mv arr pos stop = Some stop
      || consume_ascii_word arr pos stop "audio" = Some stop
      || consume_ascii_word arr pos stop "lyric" = Some stop
      || consume_ascii_word arr pos stop "lyrics" = Some stop
      || consume_ascii_word arr pos stop "visualizer" = Some stop
      || consume_ascii_word arr pos stop "hd" = Some stop
      || consume_ascii_word arr pos stop "hq" = Some stop
      || consume_ascii_word arr pos stop "4k" = Some stop
      || consume_ascii_word arr pos stop "mixed" = Some stop
      ||
      match consume_ascii_word arr pos stop "lyric" with
      | Some p1 -> (
          match consume_ws_in_range arr p1 stop with
          | Some p2 -> consume_ascii_word arr p2 stop "video" = Some stop
          | None -> false)
      | None -> false
    in
    (* 3. (feat|ft).? ws+ non-empty *)
    let match_feat () =
      let after_kw =
        match consume_ascii_word arr pos stop "feat" with
        | Some p -> Some p
        | None -> consume_ascii_word arr pos stop "ft"
      in
      match after_kw with
      | None -> false
      | Some p0 -> (
          let p1 = if p0 < stop && uchar_is_char arr.(p0) '.' then p0 + 1 else p0 in
          match consume_ws_in_range arr p1 stop with
          | Some p2 -> has_non_space arr p2 stop
          | None -> false)
    in
    match_official () || match_simple () || match_feat ()
    || is_shared_qualifier_slice ~allow_empty_mtv_in:true arr pos stop

(* Precompute folded uchars and per-span starting index in strict O(n). *)
let fold_spans_with_index spans =
  let n = Array.length spans in
  let idx = Array.make n 0 in
  let count = ref 0 in
  let rev_folded = ref [] in
  for i = 0 to n - 1 do
    idx.(i) <- !count;
    match Uucp.Case.Fold.fold spans.(i).u with
    | `Self ->
        rev_folded := spans.(i).u :: !rev_folded;
        incr count
    | `Uchars us ->
        List.iter
          (fun u ->
            rev_folded := u :: !rev_folded;
            incr count)
          us
  done;
  (Array.of_list (List.rev !rev_folded), idx, !count)

(* Strictly check only the 5 dash-qualifier families. *)
let is_dash_qualifier_only_slice arr raw_pos raw_stop =
  let pos, stop = trim_slice_bounds arr raw_pos raw_stop in
  if pos >= stop then false
  else is_shared_qualifier_slice ~allow_empty_mtv_in:false arr pos stop

let is_live_dash_tail_slice arr raw_pos raw_stop =
  let pos = skip_ws_in_range arr raw_pos raw_stop in
  let stop = raw_stop in
  let after_core =
    match consume_ascii_word arr pos stop "live" with
    | Some p -> (
        match consume_ws_in_range arr p stop with
        | Some p1 -> (
            match consume_ascii_word arr p1 stop "acoustic" with
            | Some p2 -> Some p2
            | None -> Some p)
        | None -> Some p)
    | None -> (
        match consume_ascii_word arr pos stop "acoustic" with
        | Some p -> Some p
        | None -> (
            match consume_ascii_word arr pos stop "unplugged" with
            | Some p -> Some p
            | None -> (
                match consume_ascii_word arr pos stop "mtv" with
                | None -> None
                | Some p0 -> (
                    match consume_ws_in_range arr p0 stop with
                    | None -> None
                    | Some p1 -> consume_ascii_word arr p1 stop "unplugged"))))
  in
  match after_core with
  | None -> false
  | Some p ->
      if p = stop then true
      else
        match consume_ws_in_range arr p stop with
        | None -> false
        | Some p1 -> (
            let after_prep =
              match consume_ascii_word arr p1 stop "at" with
              | Some q -> Some q
              | None -> consume_ascii_word arr p1 stop "in"
            in
            match after_prep with
            | None -> false
            | Some p2 -> (
                match consume_ws_in_range arr p2 stop with
                | Some p3 -> has_non_space arr p3 stop
                | None -> false))

(* Precompute next closer index >= i in O(n). *)
let next_closer_array spans =
  let n = Array.length spans in
  let next = Array.make n (-1) in
  let last = ref (-1) in
  for i = n - 1 downto 0 do
    if uchar_is_closer spans.(i).u then last := i;
    next.(i) <- !last
  done;
  next

(* Strip noise brackets in strict O(n) time even on adversarial inputs such
   as String.make 10_000 '(' ^ "a". *)
let strip_noise_brackets text =
  let spans = decode_spans text in
  let n = Array.length spans in
  if n = 0 then ""
  else
    let next_closer = next_closer_array spans in
    let farr, fidx, flen = fold_spans_with_index spans in
    let buf = Buffer.create (String.length text) in
    let rec loop i =
      if i >= n then Buffer.contents buf
      else if uchar_is_opener spans.(i).u then
        let c = next_closer.(i) in
        if c < 0 then (
          (* No closer anywhere ahead: emit remainder in one slice. *)
          Buffer.add_substring buf text spans.(i).b_start (String.length text - spans.(i).b_start);
          Buffer.contents buf)
        else
          let f_start = if i + 1 < n then fidx.(i + 1) else flen in
          let f_stop = fidx.(c) in
          if is_noise_phrase_slice farr f_start f_stop then (
            Buffer.add_char buf ' ';
            loop (c + 1))
          else (
            Buffer.add_substring buf text spans.(i).b_start (spans.(i).b_end - spans.(i).b_start);
            loop (i + 1))
      else (
        Buffer.add_substring buf text spans.(i).b_start (spans.(i).b_end - spans.(i).b_start);
        loop (i + 1))
    in
    loop 0

let strip_dash_tail pred text =
  let spans = decode_spans text in
  let n = Array.length spans in
  if n = 0 then text
  else
    let farr, fidx, flen = fold_spans_with_index spans in
    (* Find candidate "ws+ dash ws+" separators; take the earliest one whose tail matches pred. *)
    let rec scan i =
      if i >= n then text
      else if uchar_is_dash spans.(i).u then
        let ws_left = ref i in
        while !ws_left > 0 && is_unicode_space spans.(!ws_left - 1).u do
          decr ws_left
        done;
        let ws_right = ref (i + 1) in
        while !ws_right < n && is_unicode_space spans.(!ws_right).u do
          incr ws_right
        done;
        if !ws_left < i && !ws_right > i + 1 && !ws_right < n then
          if pred farr fidx.(!ws_right) flen then
            if !ws_left = 0 then "" else String.sub text 0 spans.(!ws_left).b_start
          else scan (i + 1)
        else scan (i + 1)
      else scan (i + 1)
    in
    scan 0

let strip_feat_tail text =
  let spans = decode_spans text in
  let n = Array.length spans in
  if n = 0 then text
  else
    let farr, fidx, flen = fold_spans_with_index spans in
    let rec scan i =
      if i >= n then text
      else if is_unicode_space spans.(i).u then
        let j = ref i in
        while !j < n && is_unicode_space spans.(!j).u do
          incr j
        done;
        if !j < n then
          let fpos = fidx.(!j) in
          let after_kw =
            match consume_ascii_word farr fpos flen "feat" with
            | Some p -> Some p
            | None -> consume_ascii_word farr fpos flen "ft"
          in
          match after_kw with
          | None -> scan !j
          | Some p0 -> (
              let p1 = if p0 < flen && uchar_is_char farr.(p0) '.' then p0 + 1 else p0 in
              match consume_ws_in_range farr p1 flen with
              | Some p2 when has_non_space farr p2 flen ->
                  if i = 0 then "" else String.sub text 0 spans.(i).b_start
              | Some _ | None -> scan !j)
        else text
      else scan (i + 1)
    in
    scan 0

let strip_title_noise text =
  let c1 = strip_noise_brackets text in
  let c2 = strip_dash_tail is_dash_qualifier_only_slice c1 in
  let c3 = strip_feat_tail c2 in
  norm_key c3

(* ------------------------------------------------------------------ *)
(* Edition detection & compatibility                                  *)
(* ------------------------------------------------------------------ *)

let lit_live_ko = decode_uchars "라이브"
let lit_cover_ko = decode_uchars "커버"
let lit_karaoke_ko = decode_uchars "노래방"
let lit_remix_ko = decode_uchars "리믹스"
let lit_acoustic_ko = decode_uchars "어쿠스틱"
let lit_inst_ko = decode_uchars "반주"
let lit_mr_jegeo = decode_uchars "제거"
let lit_mr_beojeon = decode_uchars "버전"
let lit_mr_poham = decode_uchars "포함"

let has_ascii_word arr word =
  let n = Array.length arr in
  let wlen = String.length word in
  let rec loop i =
    if i + wlen > n then false
    else if
      has_word_boundary_before arr i
      && uchars_match_ascii arr i word
      && has_word_boundary_after arr (i + wlen)
    then true
    else loop (i + 1)
  in
  loop 0

let has_lit arr lit =
  let n = Array.length arr in
  let llen = Array.length lit in
  let rec loop i =
    if i + llen > n then false
    else if uchars_match_lit arr i lit then true
    else loop (i + 1)
  in
  loop 0

let is_mr_karaoke_boundary arr pos =
  let n = Array.length arr in
  let p = skip_spaces_arr arr pos in
  if p >= n then true
  else
    let c = Uchar.to_int arr.(p) in
    if
      c = Char.code ')' || c = Char.code ']' || c = Char.code '}'
      || c = Char.code '/' || c = Char.code '-' || c = 0x2013
      || c = 0x2014 || c = Char.code ','
    then true
    else if
      uchars_match_lit arr p lit_mr_jegeo
      || uchars_match_lit arr p lit_mr_beojeon
      || uchars_match_lit arr p lit_inst_ko
      || uchars_match_lit arr p lit_mr_poham
    then true
    else
      let match_tail_word word =
        let wlen = String.length word in
        uchars_match_ascii arr p word && has_word_boundary_after arr (p + wlen)
      in
      has_word_boundary_before arr p
      && (match_tail_word "ver" || match_tail_word "version"
         || match_tail_word "track" || match_tail_word "only"
         || match_tail_word "inst" || match_tail_word "instrumental")

let has_mr_karaoke arr =
  let n = Array.length arr in
  let rec loop i =
    if i + 2 > n then false
    else if
      has_word_boundary_before arr i
      && uchar_is_char arr.(i) 'm'
      && uchar_is_char arr.(i + 1) 'r'
      && is_mr_karaoke_boundary arr (i + 2)
    then true
    else loop (i + 1)
  in
  loop 0

let has_inst_marker arr =
  let n = Array.length arr in
  let rec loop i =
    if i + 4 > n then false
    else if has_word_boundary_before arr i && uchars_match_ascii arr i "inst" then
      let p = i + 4 in
      let p1 = if p < n && uchar_is_char arr.(p) '.' then p + 1 else p in
      if has_word_boundary_after arr p1 then true else loop (i + 1)
    else loop (i + 1)
  in
  loop 0

let has_sped_up arr =
  let n = Array.length arr in
  let rec loop i =
    if i + 4 > n then false
    else if
      has_word_boundary_before arr i
      && uchars_match_ascii arr i "sped"
      && i + 4 < n
      && is_unicode_space arr.(i + 4)
    then
      let p = skip_spaces_arr arr (i + 4) in
      if uchars_match_ascii arr p "up" && has_word_boundary_after arr (p + 2) then true
      else loop (i + 1)
    else loop (i + 1)
  in
  loop 0

let editions_of_title text =
  if String.equal text "" then []
  else
    let arr = decode_uchars (casefold_utf8 text) in
    let add cond marker acc = if cond then marker :: acc else acc in
    []
    |> add (has_sped_up arr || has_ascii_word arr "nightcore" || has_ascii_word arr "slowed") Tempo_shifted
    |> add (has_ascii_word arr "instrumental" || has_inst_marker arr || has_lit arr lit_inst_ko) Instrumental
    |> add (has_ascii_word arr "acoustic" || has_lit arr lit_acoustic_ko) Acoustic
    |> add (has_ascii_word arr "remix" || has_lit arr lit_remix_ko) Remix
    |> add (has_ascii_word arr "karaoke" || has_mr_karaoke arr || has_lit arr lit_karaoke_ko) Karaoke
    |> add (has_ascii_word arr "cover" || has_lit arr lit_cover_ko) Cover
    |> add (has_ascii_word arr "unplugged") Unplugged
    |> add (has_ascii_word arr "live" || has_lit arr lit_live_ko) Live

let edition_flags_of_markers markers : L.edition_flags =
  {
    ef_live = List.mem Live markers;
    ef_unplugged = List.mem Unplugged markers;
    ef_cover = List.mem Cover markers;
    ef_karaoke = List.mem Karaoke markers;
    ef_remix = List.mem Remix markers;
    ef_acoustic = List.mem Acoustic markers;
    ef_instrumental = List.mem Instrumental markers;
    ef_tempo_shifted = List.mem Tempo_shifted markers;
  }

let edition_flags_of_title text = edition_flags_of_markers (editions_of_title text)

let editions_compatible ref_text cand_text =
  L.editions_compatible (edition_flags_of_title ref_text) (edition_flags_of_title cand_text)

let is_derivative_only_title text = L.is_derivative_only (edition_flags_of_title text)

let is_live_acoustic_only markers =
  List.for_all
    (function
      | Live | Unplugged | Acoustic -> true
      | Cover | Karaoke | Remix | Instrumental | Tempo_shifted -> false)
    markers

(* ------------------------------------------------------------------ *)
(* Bracket stripping, artist labels, bilingual titles, repair helpers *)
(* ------------------------------------------------------------------ *)

let find_trailing_bracket_start spans n =
  let end_i = ref n in
  while !end_i > 0 && is_unicode_space spans.(!end_i - 1).u do
    decr end_i
  done;
  if !end_i = 0 || not (uchar_is_closer spans.(!end_i - 1).u) then -1
  else
    let rec loop i =
      if i < 0 then -1
      else if uchar_is_closer spans.(i).u then -1
      else if uchar_is_opener spans.(i).u then i
      else loop (i - 1)
    in
    loop (!end_i - 2)

let strip_trailing_bracket text =
  let spans = decode_spans text in
  let start = find_trailing_bracket_start spans (Array.length spans) in
  if start >= 0 then trim_unicode (String.sub text 0 spans.(start).b_start)
  else trim_unicode text

let strip_trailing_balanced_parens text =
  let rec loop cur =
    let trimmed = trim_unicode cur in
    if not (String.ends_with ~suffix:")" trimmed) then trimmed
    else
      let spans = decode_spans trimmed in
      let n = Array.length spans in
      let rec find_open i depth =
        if i < 0 then -1
        else if uchar_is_char spans.(i).u ')' then find_open (i - 1) (depth + 1)
        else if uchar_is_char spans.(i).u '(' then
          if depth = 1 then i else find_open (i - 1) (depth - 1)
        else find_open (i - 1) depth
      in
      let open_idx = find_open (n - 1) 0 in
      if open_idx <= 0 then trimmed
      else loop (String.sub trimmed 0 spans.(open_idx).b_start)
  in
  loop text

let clean_fallback_title text =
  let c0 = strip_dash_tail is_dash_qualifier_only_slice (strip_noise_brackets text) in
  let rec loop cur =
    let trimmed = trim_unicode cur in
    let nxt = strip_trailing_bracket trimmed in
    let nxt = if String.equal nxt trimmed then strip_trailing_balanced_parens trimmed else nxt in
    if String.equal nxt trimmed then collapse_spaces trimmed else loop nxt
  in
  loop c0

let core_title_key ?(strip_live_tags = false) text =
  let c0 = strip_noise_brackets text in
  let c1 = strip_dash_tail is_dash_qualifier_only_slice c0 in
  let c2 = trim_unicode (strip_feat_tail c1) in
  let c3 =
    if strip_live_tags then trim_unicode (strip_dash_tail is_live_dash_tail_slice c2) else c2
  in
  let rec loop cur =
    let spans = decode_spans cur in
    let n = Array.length spans in
    let start = find_trailing_bracket_start spans n in
    if start < 0 then norm_key cur
    else
      let tail = String.sub cur spans.(start).b_start (String.length cur - spans.(start).b_start) in
      let markers = editions_of_title tail in
      if markers <> [] && not (strip_live_tags && is_live_acoustic_only markers) then norm_key cur
      else loop (trim_unicode (String.sub cur 0 spans.(start).b_start))
  in
  loop c3

let prev_word_token spans end_idx =
  let i = ref end_idx in
  while !i > 0 && is_unicode_space spans.(!i - 1).u do
    decr i
  done;
  if !i = 0 then None
  else
    let tok_end = !i in
    while !i > 0 && is_alnum_or_underscore spans.(!i - 1).u do
      decr i
    done;
    if !i = tok_end then None else Some (!i, tok_end)

let slice_folded text spans start_idx end_idx =
  if start_idx >= end_idx then ""
  else
    let b0 = spans.(start_idx).b_start in
    let b1 = spans.(end_idx - 1).b_end in
    casefold_utf8 (String.sub text b0 (b1 - b0))

let is_official_word = function
  | "official" | "oficial" -> true
  | _ -> false

let is_single_artist_noise = function
  | "official" | "oficial" | "vevo" -> true
  | _ -> false

let is_official_suffix = function
  | "channel" | "music" | "youtube" -> true
  | _ -> false

let clean_artist_label text =
  let raw = trim_unicode text in
  let spans = decode_spans raw in
  let rec loop end_idx =
    let i = ref end_idx in
    while !i > 0 && is_unicode_space spans.(!i - 1).u do
      decr i
    done;
    match prev_word_token spans !i with
    | None -> !i
    | Some (w_start, w_end) ->
        let word = slice_folded raw spans w_start w_end in
        if is_single_artist_noise word then loop w_start
        else if String.equal word "topic" then
          let j = ref w_start in
          while !j > 0 && is_unicode_space spans.(!j - 1).u do
            decr j
          done;
          if !j > 0 && uchar_is_char spans.(!j - 1).u '-' then loop (!j - 1) else !i
        else if is_official_suffix word then
          match prev_word_token spans w_start with
          | Some (p_start, p_end) ->
              let pw = slice_folded raw spans p_start p_end in
              if is_official_word pw then loop p_start
              else if String.equal word "channel" && String.equal pw "artist" then
                match prev_word_token spans p_start with
                | Some (p2_start, p2_end)
                  when is_official_word (slice_folded raw spans p2_start p2_end) ->
                    loop p2_start
                | Some _ | None -> !i
              else !i
          | None -> !i
        else !i
  in
  let stop = loop (Array.length spans) in
  if stop <= 0 then "" else trim_unicode (String.sub raw 0 spans.(stop - 1).b_end)

let split_artist_brackets text =
  let raw = trim_unicode text in
  let n = String.length raw in
  let base_buf = Buffer.create n in
  let aliases = ref [] in
  let no_paren = ref false in
  let no_brack = ref false in
  let no_brace = ref false in
  let has_no_closer = function
    | ')' -> !no_paren
    | ']' -> !no_brack
    | '}' -> !no_brace
    | _ -> true
  in
  let mark_no_closer = function
    | ')' -> no_paren := true
    | ']' -> no_brack := true
    | '}' -> no_brace := true
    | _ -> ()
  in
  let rec loop i =
    if i >= n then ()
    else
      let c = raw.[i] in
      match matching_closer c with
      | Some closer when not (has_no_closer closer) -> (
          match String.index_from_opt raw (i + 1) closer with
          | Some stop ->
              let alias = clean_artist_label (String.sub raw (i + 1) (stop - i - 1)) in
              if not (String.equal alias "") then aliases := alias :: !aliases;
              Buffer.add_char base_buf ' ';
              loop (stop + 1)
          | None ->
              mark_no_closer closer;
              Buffer.add_char base_buf c;
              loop (i + 1))
      | Some _ | None ->
          Buffer.add_char base_buf c;
          loop (i + 1)
  in
  loop 0;
  (Buffer.contents base_buf, List.rev !aliases)

let split_artist_tokens text =
  let raw = trim_unicode text in
  if String.equal raw "" then []
  else
    let spans = decode_spans raw in
    let n = Array.length spans in
    let farr, fidx, flen = fold_spans_with_index spans in
    let match_kw_span i word =
      let wlen = String.length word in
      let fpos = fidx.(i) in
      i + wlen <= n
      && fpos + wlen <= flen
      && (let end_f = if i + wlen < n then fidx.(i + wlen) else flen in
          end_f = fpos + wlen)
      && uchars_match_ascii farr fpos word
      && (i + wlen = n || not (is_word_scalar spans.(i + wlen).u))
    in
    let chunks = ref [] in
    let chunk_start = ref 0 in
    let flush_chunk stop =
      if stop > !chunk_start then
        let s = String.sub raw spans.(!chunk_start).b_start (spans.(stop - 1).b_end - spans.(!chunk_start).b_start) in
        chunks := s :: !chunks
    in
    let is_sep_char u =
      let c = Uchar.to_int u in
      c = Char.code ',' || c = Char.code '&' || c = Char.code '/'
    in
    let rec scan i =
      if i >= n then flush_chunk n
      else if is_sep_char spans.(i).u then (
        flush_chunk i;
        chunk_start := i + 1;
        scan (i + 1))
      else
        let kw_len =
          if i = 0 || not (is_word_scalar spans.(i - 1).u) then
            if match_kw_span i "feat" then Some 4
            else if match_kw_span i "ft" then Some 2
            else None
          else None
        in
        match kw_len with
        | Some k ->
            let next = if i + k < n && uchar_is_char spans.(i + k).u '.' then i + k + 1 else i + k in
            flush_chunk i;
            chunk_start := next;
            scan next
        | None -> scan (i + 1)
    in
    scan 0;
    let out = ref [] in
    List.iter
      (fun chunk ->
        let words =
          let c_spans = decode_spans chunk in
          let cn = Array.length c_spans in
          let rec split_ws i acc =
            let j = ref i in
            while !j < cn && is_unicode_space c_spans.(!j).u do
              incr j
            done;
            if !j >= cn then List.rev acc
            else
              let k = ref !j in
              while !k < cn && not (is_unicode_space c_spans.(!k).u) do
                incr k
              done;
              let w =
                String.sub chunk c_spans.(!j).b_start (c_spans.(!k - 1).b_end - c_spans.(!j).b_start)
              in
              split_ws !k (w :: acc)
          in
          split_ws 0 []
        in
        let rec collect buf = function
          | [] ->
              if buf <> [] then out := String.concat " " (List.rev buf) :: !out
          | word :: ((_ :: _) as rest)
            when buf <> [] && String.equal (casefold_utf8 word) "x" ->
              out := String.concat " " (List.rev buf) :: !out;
              collect [] rest
          | word :: rest -> collect (word :: buf) rest
        in
        collect [] words)
      (List.rev !chunks);
    List.rev !out

let starts_with_feat_or_from text =
  let trimmed = trim_unicode text in
  let spans = decode_spans trimmed in
  let n = Array.length spans in
  let i = ref 0 in
  while !i < n && uchar_is_opener spans.(!i).u do
    incr i
  done;
  while !i < n && is_unicode_space spans.(!i).u do
    incr i
  done;
  if !i >= n then false
  else
    let farr = decode_uchars (casefold_utf8 (String.sub trimmed spans.(!i).b_start (String.length trimmed - spans.(!i).b_start))) in
    let flen = Array.length farr in
    let after_theme =
      match consume_ascii_word farr 0 flen "theme" with
      | Some p -> (
          match consume_ws_in_range farr p flen with
          | Some p1 -> p1
          | None -> 0)
      | None -> 0
    in
    let is_from =
      match consume_ascii_word farr after_theme flen "from" with
      | Some p -> consume_ws_in_range farr p flen <> None
      | None -> false
    in
    let is_feat =
      match consume_ascii_word farr 0 flen "feat" with
      | Some p ->
          let p1 = if p < flen && uchar_is_char farr.(p) '.' then p + 1 else p in
          consume_ws_in_range farr p1 flen <> None
      | None -> (
          match consume_ascii_word farr 0 flen "ft" with
          | Some p ->
              let p1 = if p < flen && uchar_is_char farr.(p) '.' then p + 1 else p in
              consume_ws_in_range farr p1 flen <> None
          | None -> false)
    in
    is_from || is_feat

let is_pure_title_noise text =
  let s = trim_unicode text in
  if String.equal s "" then false
  else if starts_with_feat_or_from s then false
  else
    String.equal (strip_title_noise ("(" ^ s ^ ")")) ""
    || String.equal (strip_title_noise (" - " ^ s)) ""

let extract_feat_artist text =
  let spans = decode_spans text in
  let n = Array.length spans in
  let rec find i =
    if i >= n then ""
    else if i = 0 || not (is_word_scalar spans.(i - 1).u) then
      let kw_len =
        if i + 4 <= n && String.equal (slice_folded text spans i (i + 4)) "feat" then Some 4
        else if i + 2 <= n && String.equal (slice_folded text spans i (i + 2)) "ft" then Some 2
        else None
      in
      match kw_len with
      | Some k ->
          let p0 = i + k in
          let p1 = if p0 < n && uchar_is_char spans.(p0).u '.' then p0 + 1 else p0 in
          if p1 < n && is_unicode_space spans.(p1).u then
            let start = ref p1 in
            while !start < n && is_unicode_space spans.(!start).u do
              incr start
            done;
            let stop = ref !start in
            while
              !stop < n
              && (not (uchar_is_opener spans.(!stop).u))
              && not (uchar_is_closer spans.(!stop).u)
            do
              incr stop
            done;
            if !stop > !start then
              let raw =
                String.sub text spans.(!start).b_start (spans.(!stop - 1).b_end - spans.(!start).b_start)
              in
              clean_artist_label raw
            else ""
          else find (i + 1)
      | None -> find (i + 1)
    else find (i + 1)
  in
  find 0

let outer_quote_pairs =
  [
    ("\"", "\"");
    ("\xe2\x80\x9c", "\xe2\x80\x9d");
    ("'", "'");
    ("\xe3\x80\x8c", "\xe3\x80\x8d");
    ("\xe3\x80\x8e", "\xe3\x80\x8f");
  ]

let find_substring_from s sub start =
  let slen = String.length s in
  let sublen = String.length sub in
  if sublen = 0 then Some start
  else
    let rec loop i =
      if i + sublen > slen then None
      else
        let rec eq k =
          if k = sublen then true
          else if Char.equal s.[i + k] sub.[k] then eq (k + 1)
          else false
        in
        if eq 0 then Some i else loop (i + 1)
    in
    loop start

let is_quote_tail_boundary s after =
  let slen = String.length s in
  if after >= slen then true
  else
    let d = String.get_utf_8_uchar s after in
    let u = Uchar.utf_decode_uchar d in
    if is_unicode_space u then true
    else
      let c = Uchar.to_int u in
      c = Char.code '(' || c = Char.code '[' || c = Char.code '{'
      || c = Char.code ',' || c = Char.code '.' || c = Char.code ';'
      || c = Char.code ':' || c = Char.code '!' || c = Char.code '?'

let unwrap_leading_quoted_title text =
  let raw = trim_unicode text in
  if String.equal raw "" then ""
  else
    match
      List.find_opt (fun (opener, _) -> String.starts_with ~prefix:opener raw) outer_quote_pairs
    with
    | None -> raw
    | Some (opener, closer) ->
        let olen = String.length opener in
        let clen = String.length closer in
        let rec find_end search_from =
          match find_substring_from raw closer search_from with
          | None -> None
          | Some idx ->
              let after = idx + clen in
              if is_quote_tail_boundary raw after then Some idx else find_end after
        in
        (match find_end olen with
         | Some end_idx when end_idx > olen ->
             let inner = trim_unicode (String.sub raw olen (end_idx - olen)) in
             let tail =
               trim_unicode (String.sub raw (end_idx + clen) (String.length raw - end_idx - clen))
             in
             if String.equal inner "" then raw
             else if String.equal tail "" then inner
             else inner ^ " " ^ tail
         | Some _ | None -> raw)

let match_leading_prefix_end text_spans prefix_cf =
  let tn = Array.length text_spans in
  let pn = Array.length prefix_cf in
  if pn = 0 then None
  else
    let rec loop ti pi =
      if pi = pn then Some (if ti = 0 then 0 else text_spans.(ti - 1).b_end)
      else if ti >= tn then None
      else
        match Uucp.Case.Fold.fold text_spans.(ti).u with
        | `Self ->
            if Uchar.equal text_spans.(ti).u prefix_cf.(pi) then loop (ti + 1) (pi + 1)
            else None
        | `Uchars us ->
            let rec match_us pj = function
              | [] -> loop (ti + 1) pj
              | u :: rest ->
                  if pj < pn && Uchar.equal u prefix_cf.(pj) then match_us (pj + 1) rest
                  else None
            in
            match_us pi us
    in
    loop 0 0

let is_leading_quote_uchar u =
  let c = Uchar.to_int u in
  c = Char.code '"' || c = Char.code '\'' || c = 0x201C || c = 0x300C || c = 0x300E

let is_opening_quote_no_space u =
  let c = Uchar.to_int u in
  c = Char.code '"' || c = 0x201C || c = 0x300C || c = 0x300E

let consume_leading_prefix_sep text pos =
  let n = String.length text in
  if pos >= n then None
  else
    let rec skip_ws i =
      if i >= n then n
      else
        let d = String.get_utf_8_uchar text i in
        if is_unicode_space (Uchar.utf_decode_uchar d) then
          skip_ws (i + Uchar.utf_decode_length d)
        else i
    in
    let j = skip_ws pos in
    if j >= n then None
    else
      let dj = String.get_utf_8_uchar text j in
      let uj = Uchar.utf_decode_uchar dj in
      let j_next = j + Uchar.utf_decode_length dj in
      if uchar_is_char uj ':' || uchar_is_char uj '/' then
        let k = skip_ws j_next in
        if k < n then Some (String.sub text k (n - k)) else None
      else if j > pos && uchar_is_dash uj then
        let k = skip_ws j_next in
        if k > j_next && k < n then Some (String.sub text k (n - k)) else None
      else if j > pos && (is_leading_quote_uchar uj || not (uchar_is_opener uj)) then
        Some (String.sub text j (n - j))
      else if j = pos && is_opening_quote_no_space uj then Some (String.sub text j (n - j))
      else None

let strip_leading_artist ~artist title =
  let raw_title = trim_unicode title in
  if String.equal raw_title "" then ""
  else
    let without_brackets, aliases = split_artist_brackets artist in
    let base = clean_artist_label without_brackets in
    let full = clean_artist_label artist in
    let seen = Hashtbl.create 16 in
    let prefixes = ref [] in
    let add_prefix cand min_key_len =
      let cleaned = trim_unicode cand in
      if not (String.equal cleaned "") then
        let k = norm_key cleaned in
        if String.length k >= min_key_len && not (Hashtbl.mem seen k) then (
          Hashtbl.add seen k ();
          prefixes := cleaned :: !prefixes)
    in
    List.iter
      (fun cand ->
        add_prefix cand 1;
        List.iter
          (fun chunk -> add_prefix (clean_artist_label chunk) 2)
          (split_artist_tokens cand))
      (full :: base :: aliases);
    if !prefixes = [] then raw_title
    else
      let raw_noise_key = strip_title_noise raw_title in
      if (not (String.equal raw_noise_key "")) && Hashtbl.mem seen raw_noise_key then raw_title
      else
        let sorted =
          List.sort
            (fun a b -> Int.compare (String.length b) (String.length a))
            !prefixes
        in
        let entries = List.map (fun p -> decode_uchars (casefold_utf8 p)) sorted in
        let max_steps = Int.min (Int.max 1 (List.length entries)) 12 in
        let rec iterate step cur stripped_any =
          if step >= max_steps then (cur, stripped_any)
          else
            let spans = decode_spans cur in
            let matched =
              List.find_map
                (fun p_cf ->
                  match match_leading_prefix_end spans p_cf with
                  | None -> None
                  | Some end_pos -> consume_leading_prefix_sep cur end_pos)
                entries
            in
            match matched with
            | None -> (cur, stripped_any)
            | Some rest ->
                let next = trim_unicode rest in
                if String.equal next "" then (raw_title, false)
                else iterate (step + 1) next true
        in
        let cur, stripped_any = iterate 0 raw_title false in
        if not stripped_any then raw_title
        else
          let unwrapped = unwrap_leading_quoted_title cur in
          let cleaned = collapse_spaces (strip_noise_brackets unwrapped) in
          if (not (String.equal cleaned "")) && not (String.equal (norm_key cleaned) "") then
            cleaned
          else raw_title

let starts_with_feat_prefix text =
  let farr = decode_uchars (casefold_utf8 text) in
  let flen = Array.length farr in
  match consume_ascii_word farr 0 flen "feat" with
  | Some p ->
      let p1 = if p < flen && uchar_is_char farr.(p) '.' then p + 1 else p in
      p1 < flen && is_unicode_space farr.(p1)
  | None -> (
      match consume_ascii_word farr 0 flen "ft" with
      | Some p ->
          let p1 = if p < flen && uchar_is_char farr.(p) '.' then p + 1 else p in
          p1 < flen && is_unicode_space farr.(p1)
      | None -> false)

let extract_bilingual_inner_title text =
  let cleaned = trim_unicode text in
  let len = String.length cleaned in
  let rec loop pos =
    match String.index_from_opt cleaned pos '(' with
    | None -> None
    | Some open_idx ->
        if open_idx = 0 then None
        else
          let outer = trim_unicode (String.sub cleaned 0 open_idx) in
          if String.equal outer "" || not (is_ascii_string outer) then None
          else
            let rec find_close i depth =
              if i >= len then -1
              else
                match cleaned.[i] with
                | '(' -> find_close (i + 1) (depth + 1)
                | ')' -> if depth = 1 then i else find_close (i + 1) (depth - 1)
                | _ -> find_close (i + 1) depth
            in
            let close_idx = find_close open_idx 0 in
            if close_idx = -1 then None
            else
              let inner_raw =
                trim_unicode (String.sub cleaned (open_idx + 1) (close_idx - open_idx - 1))
              in
              let next_pos = close_idx + 1 in
              if
                String.equal inner_raw ""
                || starts_with_feat_prefix inner_raw
                || (not (has_cjk_or_hangul inner_raw))
                || editions_of_title inner_raw <> []
              then loop next_pos
              else
                let inner0 = strip_trailing_balanced_parens inner_raw in
                let inner1 = strip_noise_brackets inner0 in
                let inner2 = trim_unicode (strip_feat_tail inner1) in
                let rec peel cur =
                  let nxt = strip_trailing_bracket cur in
                  let nxt = if String.equal nxt cur then strip_trailing_balanced_parens cur else nxt in
                  if String.equal nxt cur then collapse_spaces cur else peel nxt
                in
                let inner = peel inner2 in
                if (not (String.equal inner "")) && has_cjk_or_hangul inner then Some inner
                else loop next_pos
  in
  loop 0

let artist_parts text =
  let without_brackets, aliases = split_artist_brackets text in
  let tbl = Hashtbl.create 8 in
  List.iter
    (fun cand ->
      List.iter
        (fun chunk ->
          let norm = norm_key (clean_artist_label chunk) in
          if not (String.equal norm "") then Hashtbl.replace tbl norm ())
        (split_artist_tokens cand))
    (clean_artist_label without_brackets :: aliases);
  tbl

let artist_matches ref_artist cand_artist =
  let nr = norm_key (clean_artist_label ref_artist) in
  let nc = norm_key (clean_artist_label cand_artist) in
  if String.equal nr "" || String.equal nc "" then false
  else if String.equal nr nc then true
  else
    let pr = artist_parts ref_artist in
    let pc = artist_parts cand_artist in
    Hashtbl.fold (fun k () acc -> acc || Hashtbl.mem pc k) pr false

let title_matches ref_title cand_title =
  let nr = strip_title_noise ref_title in
  let nc = strip_title_noise cand_title in
  (not (String.equal nr "")) && (not (String.equal nc "")) && String.equal nr nc

(* ------------------------------------------------------------------ *)
(* Search planning (delegating decisions to Radio_recording_laws)     *)
(* ------------------------------------------------------------------ *)

type internal_plan = {
  public : search_plan;
  raw_title : string;
  repaired_editions : L.edition_flags option;
}

let is_generic_channel_key = function
  | "unknown artist" | "spotify" | "soundcloud" -> true
  | _ -> false

let first_non_empty = function
  | [] -> ""
  | xs -> (
      match List.find_opt (fun s -> not (String.equal (trim_unicode s) "")) xs with
      | Some s -> s
      | None -> "")

let is_youtube_source = function
  | Youtube -> true
  | Apple_music | Spotify | Soundcloud | Local | Vault -> false

let build_catalog_queries
    ~artist_q
    ~raw_title
    ~effective_title
    ~channel_alias
    ~swapped_credit =
  let without_brackets, aliases = split_artist_brackets artist_q in
  let clean_artist_base =
    let c = clean_artist_label without_brackets in
    if not (String.equal c "") then c else clean_artist_label artist_q
  in
  let alias_or_artist =
    match aliases with
    | a :: _ -> a
    | [] -> if not (String.equal clean_artist_base "") then clean_artist_base else artist_q
  in
  let primary_query = trim_unicode (artist_q ^ " " ^ raw_title) in
  let clean_title = clean_fallback_title effective_title in
  let inner_title =
    match extract_bilingual_inner_title raw_title with
    | Some _ as hit -> hit
    | None -> extract_bilingual_inner_title effective_title
  in
  let base_t = first_non_empty [ clean_title; effective_title; raw_title ] in
  let raw_fallbacks = ref [] in
  let push q =
    let t = trim_unicode q in
    if not (String.equal t "") then raw_fallbacks := t :: !raw_fallbacks
  in
  if not (String.equal clean_title "") then push (alias_or_artist ^ " " ^ clean_title);
  (match inner_title with
   | Some it -> push (alias_or_artist ^ " " ^ it)
   | None -> ());
  if (not (String.equal effective_title "")) && not (String.equal effective_title raw_title)
  then push (alias_or_artist ^ " " ^ effective_title);
  (match channel_alias with
   | Some ca -> push (ca ^ " " ^ base_t)
   | None -> ());
  let parts = split_artist_tokens clean_artist_base in
  (match parts with
   | first :: (_ :: _ as rest) -> (
       match List.rev rest with
       | last :: _ ->
           push (last ^ " " ^ base_t);
           push (first ^ " " ^ base_t)
       | [] -> ())
   | [] | [ _ ] -> ());
  (match swapped_credit with
   | Some (sa, st) -> push (sa ^ " " ^ st)
   | None -> ());
  let seen = Hashtbl.create 8 in
  Hashtbl.replace seen (query_fold_key primary_query) ();
  let fallbacks = ref [] in
  let count = ref 0 in
  List.iter
    (fun fq ->
      if !count < 4 then
        let k = query_fold_key fq in
        if (not (String.equal k "")) && not (Hashtbl.mem seen k) then (
          Hashtbl.add seen k ();
          fallbacks := fq :: !fallbacks;
          incr count))
    (List.rev !raw_fallbacks);
  let queries =
    (if String.equal primary_query "" then [] else [ primary_query ])
    @ List.rev !fallbacks
  in
  let us_bridge_query =
    let uq = trim_unicode (alias_or_artist ^ " " ^ base_t) in
    if String.equal uq "" then None else Some uq
  in
  (queries, us_bridge_query)

let derive_internal_plan (ref_track : reference_track) : (internal_plan, rejection_reason) result =
  match ref_track.source with
  | Youtube ->
      if is_derivative_only_title ref_track.title then Error Derivative_only_reference
      else if ref_track.duration_s <= 0 then Error Unmeasured_reference_duration
      else
        let channel_label =
          match ref_track.channel with
          | None -> ""
          | Some c -> trim_unicode c
        in
        let is_topic = String.ends_with ~suffix:" - Topic" channel_label in
        let raw_channel_artist =
          if (not (String.equal channel_label "")) && not is_topic then
            clean_artist_label channel_label
          else ""
        in
        let channel_artist =
          if
            (not (String.equal raw_channel_artist ""))
            && not (is_generic_channel_key (norm_key raw_channel_artist))
          then raw_channel_artist
          else ""
        in
        let artist_q0 = if is_topic then clean_artist_label channel_label else ref_track.artist in
        let raw_title0 = ref_track.title in
        let feat_artist = extract_feat_artist artist_q0 in
        let repair_choice =
          L.choose_pure_noise_repair
            (is_youtube_source ref_track.source)
            is_topic
            (is_pure_title_noise raw_title0)
            (not (String.equal (strip_title_noise artist_q0) ""))
            (not (String.equal feat_artist ""))
            (not (String.equal channel_artist ""))
        in
        let artist_q, raw_title, repaired_editions =
          match repair_choice with
          | L.RC_none -> (artist_q0, raw_title0, None)
          | L.RC_use_feat ->
              let repaired_title = unwrap_leading_quoted_title artist_q0 in
              (feat_artist, repaired_title, Some (edition_flags_of_title repaired_title))
          | L.RC_use_channel ->
              let repaired_title = unwrap_leading_quoted_title artist_q0 in
              (channel_artist, repaired_title, Some (edition_flags_of_title repaired_title))
        in
        let repaired_derivative =
          match repaired_editions with
          | Some ed -> L.is_derivative_only ed
          | None -> false
        in
        if repaired_derivative then Error Derivative_only_reference
        else
          let channel_alias =
            if
              (not (String.equal channel_artist ""))
              && is_cross_script_alias ~primary:artist_q ~alias:channel_artist
            then Some channel_artist
            else None
          in
          let effective_title = strip_leading_artist ~artist:artist_q raw_title in
          let swapped_credit =
            if is_topic then None
            else
              let sa = clean_artist_label (strip_noise_brackets raw_title) in
              let st = clean_artist_label artist_q in
              if
                (not (String.equal sa ""))
                && (not (String.equal st ""))
                && not (String.equal (norm_key sa) (norm_key st))
              then Some (sa, st)
              else None
          in
          let queries, us_bridge_query =
            build_catalog_queries
              ~artist_q
              ~raw_title
              ~effective_title
              ~channel_alias
              ~swapped_credit
          in
          Ok
            {
              public =
                {
                  effective_artist = artist_q;
                  effective_title;
                  channel_alias;
                  swapped_credit;
                  queries;
                  us_bridge_query;
                };
              raw_title;
              repaired_editions;
            }
  | Apple_music | Spotify ->
      if ref_track.duration_s <= 0 then Error Unmeasured_reference_duration
      else
        let effective_artist = trim_unicode ref_track.artist in
        let raw_title = trim_unicode ref_track.title in
        let effective_title = strip_leading_artist ~artist:effective_artist raw_title in
        let queries, us_bridge_query =
          build_catalog_queries
            ~artist_q:effective_artist
            ~raw_title
            ~effective_title
            ~channel_alias:None
            ~swapped_credit:None
        in
        Ok
          {
            public =
              {
                effective_artist;
                effective_title;
                channel_alias = None;
                swapped_credit = None;
                queries;
                us_bridge_query;
              };
            raw_title;
            repaired_editions = None;
          }
  | Soundcloud | Local | Vault ->
      if ref_track.duration_s <= 0 then Error Unmeasured_reference_duration
      else
        let effective_artist = trim_unicode ref_track.artist in
        let effective_title = trim_unicode ref_track.title in
        Ok
          {
            public =
              {
                effective_artist;
                effective_title;
                channel_alias = None;
                swapped_credit = None;
                queries = [];
                us_bridge_query = None;
              };
            raw_title = ref_track.title;
            repaired_editions = None;
          }

let derive_search_plan ref_track = Result.map (fun p -> p.public) (derive_internal_plan ref_track)

(* ------------------------------------------------------------------ *)
(* Candidate evaluation and selection (delegated to Rocq laws)        *)
(* ------------------------------------------------------------------ *)

let artist_evidence_of_law = function
  | L.AE_primary_artist -> Primary_artist
  | L.AE_cross_script_channel_alias -> Cross_script_channel_alias
  | L.AE_swapped_youtube_credit -> Swapped_youtube_credit

let title_evidence_of_law = function
  | L.TE_isrc_verified -> Isrc_verified
  | L.TE_exact_normalized -> Exact_normalized
  | L.TE_core_title -> Core_title
  | L.TE_bilingual_inner -> Bilingual_inner
  | L.TE_extended_tail_exact -> Extended_tail_exact
  | L.TE_extended_tail_edition_core -> Extended_tail_edition_core

let rejection_reason_of_law = function
  | L.RR_derivative_only_reference -> Derivative_only_reference
  | L.RR_unmeasured_reference_duration -> Unmeasured_reference_duration
  | L.RR_excluded_candidate -> Excluded_candidate
  | L.RR_not_playable -> Not_playable
  | L.RR_unmeasured_candidate_duration -> Unmeasured_candidate_duration
  | L.RR_isrc_mismatch -> Isrc_mismatch
  | L.RR_duration_exceeded -> Duration_exceeded
  | L.RR_edition_incompatible -> Edition_incompatible
  | L.RR_artist_mismatch -> Artist_mismatch
  | L.RR_title_mismatch -> Title_mismatch

(* The song's own name inside a title such as "Meaning of you (너의 의미)". A
   video's shortened title can lose it, so its full title is read too. *)
let inner_title ~title ~raw_title =
  match extract_bilingual_inner_title title with
  | Some _ as hit -> hit
  | None -> Option.bind raw_title extract_bilingual_inner_title

let title_match_facts_of ~title ~raw_title (cand : candidate_track) : L.title_match_facts =
  let cand_title = cand.title in
  let ref_full = title ^ " " ^ raw_title in
  let exact = title_matches title cand_title in
  let ref_core = core_title_key ~strip_live_tags:false title in
  let core =
    (not (String.equal ref_core ""))
    && String.equal ref_core (core_title_key ~strip_live_tags:false cand_title)
  in
  let ref_inner = inner_title ~title ~raw_title:(Some raw_title) in
  let cand_inner = inner_title ~title:cand_title ~raw_title:cand.raw_title in
  let bilingual =
    (match ref_inner with
     | Some ri -> title_matches ri cand_title
     | None -> false)
    ||
    match cand_inner with
    | Some ci -> title_matches title ci
    | None -> false
  in
  let edition_core =
    editions_of_title ref_full <> []
    &&
    let ref_live_core = core_title_key ~strip_live_tags:true title in
    (not (String.equal ref_live_core ""))
    && String.equal ref_live_core (core_title_key ~strip_live_tags:true cand_title)
  in
  { tm_exact = exact; tm_core = core; tm_bilingual = bilingual; tm_edition_core = edition_core }

let ref_facts_of (ref_track : reference_track) (plan : internal_plan) : L.reference_facts =
  let raw_title = plan.raw_title in
  let eff_title = plan.public.effective_title in
  let rf_editions = edition_flags_of_title (raw_title ^ " " ^ eff_title) in
  let rf_swapped_editions =
    match plan.public.swapped_credit with
    | Some (_sa, st) -> Some (edition_flags_of_title (st ^ " " ^ raw_title))
    | None -> None
  in
  {
    rf_is_youtube = is_youtube_source ref_track.source;
    rf_duration_s = ref_track.duration_s;
    rf_editions;
    rf_repaired_editions = plan.repaired_editions;
    rf_has_channel_alias = Option.is_some plan.public.channel_alias;
    rf_swapped_editions;
  }

(* YouTube makes a channel named "<artist> - Topic" for the recordings a label
   delivers. The key drops the dash. *)
let channel_kind_of ~artist channel : L.channel_kind =
  match channel with
  | None -> L.CK_other
  | Some name ->
      let key = norm_key name in
      if String.equal key (norm_key (artist ^ " topic")) then L.CK_topic
      else if String.equal key (norm_key artist) then L.CK_artist
      else L.CK_other

let candidate_facts_of
    ~(ref_track : reference_track)
    ~(plan : internal_plan)
    ~(excluded_ids : string list)
    ~(preferred_isrc : isrc option)
    ~(id_rank : int)
    (cand : candidate_track) : L.candidate_facts =
  let cf_isrc_rel, cf_has_isrc, cf_is_preferred_isrc =
    match (ref_track.isrc, cand.isrc) with
    | Some r, Some c ->
        let pref =
          match preferred_isrc with
          | Some p -> equal_isrc p c
          | None -> false
        in
        ((if equal_isrc r c then L.IR_match else L.IR_mismatch), true, pref)
    | None, Some c -> (
        match preferred_isrc with
        | Some p when equal_isrc p c -> (L.IR_preferred_match, true, true)
        | Some _ | None -> (L.IR_none, true, false))
    | Some _, None | None, None -> (L.IR_none, false, false)
  in
  let raw_title = plan.raw_title in
  let eff_title = plan.public.effective_title in
  let has_eff_alt =
    (not (String.equal eff_title "")) && not (String.equal eff_title raw_title)
  in
  let cf_alias_artist_matches =
    match plan.public.channel_alias with
    | Some ca -> artist_matches ca cand.artist
    | None -> false
  in
  let cf_swapped_artist_matches, cf_swapped_title_matches =
    match plan.public.swapped_credit with
    | Some (sa, st) -> (artist_matches sa cand.artist, title_matches st cand.title)
    | None -> (false, false)
  in
  {
    cf_id_rank = id_rank;
    cf_excluded = List.exists (String.equal cand.id) excluded_ids;
    cf_playable = cand.playable;
    cf_duration_s = cand.duration_s;
    cf_isrc_rel;
    cf_has_isrc;
    cf_is_preferred_isrc;
    cf_editions =
      edition_flags_of_title
        (match cand.raw_title with
         | Some full -> cand.title ^ " " ^ full
         | None -> cand.title);
    cf_primary_artist_matches = artist_matches plan.public.effective_artist cand.artist;
    cf_alias_artist_matches;
    cf_raw_title_match = title_match_facts_of ~title:raw_title ~raw_title cand;
    cf_eff_title_match =
      (if has_eff_alt then
         Some (title_match_facts_of ~title:eff_title ~raw_title cand)
       else None);
    cf_swapped_artist_matches;
    cf_swapped_title_matches;
    cf_channel = channel_kind_of ~artist:plan.public.effective_artist cand.channel;
  }

let match_record_of_verdict (cand : candidate_track) (v : L.accepted_verdict) : match_record =
  {
    candidate_id = cand.id;
    tier = v.av_tier;
    rank = v.av_rank;
    duration_delta_s = v.av_duration_delta_s;
    artist_evidence = artist_evidence_of_law v.av_artist_evidence;
    title_evidence = title_evidence_of_law v.av_title_evidence;
    isrc = cand.isrc;
  }

let evaluation_of_law (cand : candidate_track) = function
  | L.EV_accepted v -> Accepted (match_record_of_verdict cand v)
  | L.EV_rejected (_, reason) ->
      Rejected { candidate_id = cand.id; reason = rejection_reason_of_law reason }

let evaluate_candidate ref_track ~excluded_ids cand =
  match derive_internal_plan ref_track with
  | Error reason -> Rejected { candidate_id = cand.id; reason }
  | Ok plan ->
      let rf = ref_facts_of ref_track plan in
      let cf = candidate_facts_of ~ref_track ~plan ~excluded_ids ~preferred_isrc:None ~id_rank:0 cand in
      evaluation_of_law cand (L.decide_candidate L.default_thresholds rf cf)

let select_best ref_track ~excluded_ids ~preferred_isrc candidates =
  match candidates with
  | [] -> { winner = None; evaluations = [] }
  | placeholder :: _ -> (
      match derive_internal_plan ref_track with
      | Error reason ->
          let evaluations =
            List.map (fun (cand : candidate_track) -> Rejected { candidate_id = cand.id; reason }) candidates
          in
          { winner = None; evaluations }
      | Ok plan ->
          let rf = ref_facts_of ref_track plan in
          let indexed = List.mapi (fun orig_i (c : candidate_track) -> (orig_i, c)) candidates in
          let sorted_by_id =
            List.sort
              (fun (i1, (c1 : candidate_track)) (i2, (c2 : candidate_track)) ->
                let cmp = String.compare c1.id c2.id in
                if cmp <> 0 then cmp else Int.compare i1 i2)
              indexed
          in
          let n = List.length candidates in
          let cands_by_rank = Array.make n placeholder in
          let rank_of_orig = Array.make n 0 in
          List.iteri
            (fun rank (orig_i, c) ->
              cands_by_rank.(rank) <- c;
              rank_of_orig.(orig_i) <- rank)
            sorted_by_id;
          let facts_list =
            List.map
              (fun (orig_i, c) ->
                candidate_facts_of
                  ~ref_track
                  ~plan
                  ~excluded_ids
                  ~preferred_isrc
                  ~id_rank:rank_of_orig.(orig_i)
                  c)
              indexed
          in
          let winner =
            match L.select_winner L.default_thresholds rf facts_list with
            | Some v -> Some (match_record_of_verdict cands_by_rank.(v.L.av_id_rank) v)
            | None -> None
          in
          let evaluations =
            List.map2
              (fun (_, c) cf -> evaluation_of_law c (L.decide_candidate L.default_thresholds rf cf))
              indexed
              facts_list
          in
          { winner; evaluations })

let settle_pair ~duration_s (first : candidate_track) (second : candidate_track) =
  let isrcs_differ =
    match (first.isrc, second.isrc) with
    | Some a, Some b -> not (equal_isrc a b)
    | Some _, None | None, Some _ | None, None -> false
  in
  L.settle_pair
    L.default_thresholds
    duration_s
    first.duration_s
    second.duration_s
    isrcs_differ
    (edition_flags_of_title first.title)
    (edition_flags_of_title second.title)
