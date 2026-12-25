let contains_substring ~needle haystack =
  let n_len = String.length needle in
  let h_len = String.length haystack in
  if n_len = 0 then true
  else if n_len > h_len then false
  else
    let limit = h_len - n_len in
    let rec scan i =
      if i > limit then false
      else if String.equal (String.sub haystack i n_len) needle then true
      else scan (i + 1)
    in
    scan 0

(* -------------------------------------------------------------------------- *)
(* 1. Cli_args                                                                *)
(* -------------------------------------------------------------------------- *)

let empty_env _ = None

(* -------------------------------------------------------------------------- *)
(* 4. Cmd_executor                                                            *)
(* -------------------------------------------------------------------------- *)

let make_temp_dir () =
  let base = Filename.temp_file "masc_tui_app_test_" "" in
  Sys.remove base;
  Unix.mkdir base 0o700;
  base

