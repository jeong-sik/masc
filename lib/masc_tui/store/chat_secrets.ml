open Masc_tui_term
open Masc_tui_ui

let is_secret_token_char = function
  | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '-' | '.' | '/' | '+' | '=' ->
      true
  | _ -> false

let is_ident_char = function
  | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '-' -> true
  | _ -> false

let is_horiz_ws = function ' ' | '\t' -> true | _ -> false
let is_ascii_ws = function ' ' | '\t' | '\n' | '\r' -> true | _ -> false

let is_unquoted_val_char = function
  | ',' | ';' | '}' | ']' | '"' | '\'' | '\\' | ' ' | '\t' | '\n' | '\r' -> false
  | _ -> true

let scan_cookie_header_value ~enclosed_in_double_quote ~enclosed_in_single_quote
    raw start =
  let len = String.length raw in
  let rec skip_quoted q k =
    if k >= len then len
    else
      match raw.[k] with
      | '\n' | '\r' -> k
      | '"' when enclosed_in_double_quote && not (Char.equal q '"') -> k
      | '\\'
        when k + 1 < len
             && (not (Char.equal raw.[k + 1] '\n'))
             && not (Char.equal raw.[k + 1] '\r') ->
          skip_quoted q (k + 2)
      | c when Char.equal c q -> k + 1
      | _ -> skip_quoted q (k + 1)
  in
  let rec prev_non_horiz_ws p =
    if p >= start && is_horiz_ws raw.[p] then prev_non_horiz_ws (p - 1) else p
  in
  let rec next_non_horiz_ws p =
    if p < len && is_horiz_ws raw.[p] then next_non_horiz_ws (p + 1) else p
  in
  let opens_pair_value j =
    let prev_pos = prev_non_horiz_ws (j - 1) in
    prev_pos >= start
    && Char.equal raw.[prev_pos] '='
    &&
    let next_pos = next_non_horiz_ws (j + 1) in
    next_pos < len
    &&
    match raw.[next_pos] with
    | ',' | '}' | ']' | '\n' | '\r' -> false
    | _ -> true
  in
  let rec loop j =
    if j >= len then len
    else
      match raw.[j] with
      | '\n' | '\r' | '}' | ']' -> j
      | '\\'
        when j + 1 < len
             && (Char.equal raw.[j + 1] '"'
                 || Char.equal raw.[j + 1] '\''
                 || Char.equal raw.[j + 1] '\\') ->
          loop (j + 2)
      | '"' ->
          if opens_pair_value j then loop (skip_quoted '"' (j + 1)) else j
      | '\'' ->
          if opens_pair_value j then loop (skip_quoted '\'' (j + 1))
          else if enclosed_in_single_quote then
            let next_pos = next_non_horiz_ws (j + 1) in
            if
              next_pos >= len
              ||
              match raw.[next_pos] with
              | ',' | '}' | ']' | '\n' | '\r' -> true
              | _ -> false
            then j
            else loop (j + 1)
          else
            (* RFC 6265 §4.1.1: apostrophe (%x27) is a valid unquoted
               cookie-octet; keep scanning the rest of the header value. *)
            loop (j + 1)
      | _ -> loop (j + 1)
  in
  loop start

let is_cookie_header_key key =
  match String.lowercase_ascii key with
  | "cookie" | "set-cookie" -> true
  | _ -> false

let is_http_auth_scheme s =
  match String.lowercase_ascii s with
  | "bearer" | "basic" | "token" | "digest" | "apikey" | "api-key"
  | "aws4-hmac-sha256" ->
      true
  | _ -> false

let starts_at_ci s idx prefix =
  let plen = String.length prefix in
  idx + plen <= String.length s
  &&
  let rec loop k =
    k >= plen
    || (Char.equal (Char.lowercase_ascii s.[idx + k])
          (Char.lowercase_ascii prefix.[k])
        && loop (k + 1))
  in
  loop 0

let starts_at_exact s idx prefix =
  let plen = String.length prefix in
  idx + plen <= String.length s
  &&
  let rec loop k =
    k >= plen || (Char.equal s.[idx + k] prefix.[k] && loop (k + 1))
  in
  loop 0

let scan_while s pred from =
  let len = String.length s in
  let rec loop i = if i < len && pred s.[i] then loop (i + 1) else i in
  loop from

(* Horizontal whitespace plus at most one single line break (\r\n | \n | \r)
   and following horizontal whitespace. Stops before a second line break so a
   blank-line paragraph break (\n\n, \r\n\r\n, \n \n) never pulls prose on the
   next paragraph into a preceding secret key or Bearer token. *)
let scan_sep_ws s from =
  let len = String.length s in
  let j = scan_while s is_horiz_ws from in
  if j >= len then j
  else if Char.equal s.[j] '\r' then
    let after_nl =
      if j + 1 < len && Char.equal s.[j + 1] '\n' then j + 2 else j + 1
    in
    scan_while s is_horiz_ws after_nl
  else if Char.equal s.[j] '\n' then
    scan_while s is_horiz_ws (j + 1)
  else j

let find_pem_private_key_end s i =
  let len = String.length s in
  if not (starts_at_ci s i "-----BEGIN ") then None
  else
    let rec find_hdr_end j =
      if j + 5 > len then None
      else if Char.equal s.[j] '\n' || Char.equal s.[j] '\r' || Char.equal s.[j] '"'
      then None
      else if starts_at_exact s j "-----" then Some (j + 5)
      else find_hdr_end (j + 1)
    in
    match find_hdr_end (i + 11) with
    | None -> None
    | Some hdr_end ->
        let hdr = String.lowercase_ascii (String.sub s i (hdr_end - i)) in
        let needle = "private key" in
        let nlen = String.length needle in
        let hlen = String.length hdr in
        let rec has_priv k =
          k + nlen <= hlen
          && (String.equal (String.sub hdr k nlen) needle || has_priv (k + 1))
        in
        if not (has_priv 0) then None
        else
          let rec find_end j esc =
            if j >= len then len
            else if esc then find_end (j + 1) false
            else if Char.equal s.[j] '\\' then find_end (j + 1) true
            else if Char.equal s.[j] '"' then j
            else if starts_at_ci s j "-----END " then
              let rec close_dashes k =
                if k + 5 > len then len
                else if starts_at_exact s k "-----" then k + 5
                else if
                  Char.equal s.[k] '\n'
                  || Char.equal s.[k] '\r'
                  || Char.equal s.[k] '"'
                then k
                else close_dashes (k + 1)
              in
              close_dashes (j + 9)
            else find_end (j + 1) false
          in
          Some (find_end hdr_end false)

let find_url_cred_end s i =
  let len = String.length s in
  if not (starts_at_exact s i "://") then None
  else
    let rec scan j saw_colon =
      if j >= len then None
      else
        match s.[j] with
        | ' ' | '\t' | '\n' | '\r' | '/' | '"' | '\'' -> None
        | '@' -> if saw_colon && j > i + 3 then Some j else None
        | ':' -> scan (j + 1) true
        | _ -> scan (j + 1) saw_colon
    in
    scan (i + 3) false

(* Whether [pos] starts a separate key-value assignment ([key: ...] or
   [key = ...]), so an empty assignment before a line break (e.g.
   [accessToken =\npassword = fake1]) or an outer secret key before a spaced
   inner secret key does not consume the following key name as its value and
   leave that key's secret exposed. *)
let starts_key_assignment ~crossed_line_break s pos =
  let len = String.length s in
  if pos >= len || not (is_ident_char (String.unsafe_get s pos)) then false
  else
    let k_end = scan_while s is_ident_char pos in
    let after_q =
      if
        k_end < len
        && (let c = String.unsafe_get s k_end in
            Char.equal c '"' || Char.equal c '\'')
      then k_end + 1
      else k_end
    in
    let sep = scan_while s is_horiz_ws after_q in
    if sep >= len then false
    else
      let sc = String.unsafe_get s sep in
      let next = sep + 1 in
      let has_space_around =
        sep > after_q
        || (next < len && is_horiz_ws (String.unsafe_get s next))
      in
      let next_is_secret =
        Secret_key_name.is_secret (String.sub s pos (k_end - pos))
      in
      let allows_split =
        if crossed_line_break then next_is_secret || has_space_around
        else next_is_secret && has_space_around
      in
      if Char.equal sc '=' then
        let not_eq_padding =
          next < len
          && (not (Char.equal (String.unsafe_get s next) '='))
          && (not (Char.equal (String.unsafe_get s next) '\n'))
          && not (Char.equal (String.unsafe_get s next) '\r')
        in
        not_eq_padding && allows_split
      else if Char.equal sc ':' then
        (not (starts_at_exact s sep "://")) && allows_split
      else false

let scrub_secrets_in_text_with ~replacement raw =
  let len = String.length raw in
  let buf_ref = ref None in
  let flushed = ref 0 in
  let ensure_buf up_to =
    let b =
      match !buf_ref with
      | Some b -> b
      | None ->
          let b = Buffer.create len in
          buf_ref := Some b;
          b
    in
    if up_to > !flushed then begin
      Buffer.add_substring b raw !flushed (up_to - !flushed);
      flushed := up_to
    end;
    b
  in
  let scan_quoted b start_pos =
    let qch = String.unsafe_get raw start_pos in
    Buffer.add_char b qch;
    Buffer.add_string b replacement;
    let rec scan_q j esc =
      if j >= len then len
      else if esc then scan_q (j + 1) false
      else
        let c = String.unsafe_get raw j in
        if Char.equal c '\\' then scan_q (j + 1) true
        else if Char.equal c qch then (
          Buffer.add_char b qch;
          j + 1)
        else scan_q (j + 1) false
    in
    scan_q (start_pos + 1) false
  in
  let rec loop i =
    if i >= len then ()
    else
      let ch = String.unsafe_get raw i in
      match if Char.equal ch '-' then find_pem_private_key_end raw i else None with
      | Some pem_end ->
          let b = ensure_buf i in
          Buffer.add_string b replacement;
          flushed := pem_end;
          loop pem_end
      | None -> (
          match if Char.equal ch ':' then find_url_cred_end raw i else None with
          | Some at_pos ->
              let b = ensure_buf i in
              Buffer.add_string b "://";
              Buffer.add_string b replacement;
              Buffer.add_char b '@';
              flushed := at_pos + 1;
              loop (at_pos + 1)
          | None ->
              let prev_ok =
                i = 0 || not (is_ident_char (String.unsafe_get raw (i - 1)))
              in
              if
                prev_ok
                && (Char.equal ch 'b' || Char.equal ch 'B')
                && starts_at_ci raw i "bearer"
                && i + 6 < len
                && is_ascii_ws (String.unsafe_get raw (i + 6))
              then begin
                let val_start = scan_sep_ws raw (i + 6) in
                let val_end =
                  scan_while raw is_secret_token_char val_start
                in
                if val_end > val_start then begin
                  let b = ensure_buf i in
                  Buffer.add_string b "Bearer ";
                  Buffer.add_string b replacement;
                  flushed := val_end;
                  loop val_end
                end
                else loop (i + 1)
              end
              else if is_ident_char ch then begin
                let key_end = scan_while raw is_ident_char i in
                if not prev_ok then loop key_end
                else
                  let after_q =
                    if
                      key_end < len
                      && (let c = String.unsafe_get raw key_end in
                          Char.equal c '"' || Char.equal c '\'')
                    then key_end + 1
                    else key_end
                  in
                  let sep_pos = scan_while raw is_horiz_ws after_q in
                  if
                    sep_pos < len
                    && (let sc = String.unsafe_get raw sep_pos in
                        Char.equal sc ':' || Char.equal sc '=')
                  then
                    let key = String.sub raw i (key_end - i) in
                    if Secret_key_name.is_secret key then begin
                      let horiz_end = scan_while raw is_horiz_ws (sep_pos + 1) in
                      let val_start = scan_sep_ws raw (sep_pos + 1) in
                      let crossed_line_break = val_start > horiz_end in
                      if val_start >= len then ()
                      else
                        let vc = String.unsafe_get raw val_start in
                        match
                          if Char.equal vc '-' then
                            find_pem_private_key_end raw val_start
                          else None
                        with
                        | Some pem_end ->
                            let b = ensure_buf val_start in
                            Buffer.add_string b replacement;
                            flushed := pem_end;
                            loop pem_end
                        | None ->
                            if
                              crossed_line_break
                              && starts_key_assignment ~crossed_line_break:true
                                   raw val_start
                            then loop val_start
                            else if
                              Char.equal (String.unsafe_get raw sep_pos) ':'
                              && is_cookie_header_key key
                            then begin
                              let enclosed_in_double_quote =
                                i > 0
                                && Char.equal (String.unsafe_get raw (i - 1)) '"'
                              in
                              let enclosed_in_single_quote =
                                i > 0
                                && Char.equal (String.unsafe_get raw (i - 1)) '\''
                              in
                              let val_end =
                                scan_cookie_header_value
                                  ~enclosed_in_double_quote
                                  ~enclosed_in_single_quote raw val_start
                              in
                              if val_end = val_start then loop val_start
                              else begin
                                let b = ensure_buf val_start in
                                Buffer.add_string b replacement;
                                flushed := val_end;
                                loop val_end
                              end
                            end
                            else if Char.equal vc '"' || Char.equal vc '\'' then
                              begin
                                let b = ensure_buf val_start in
                                let next_i = scan_quoted b val_start in
                                flushed := next_i;
                                loop next_i
                              end
                            else if
                              (not crossed_line_break)
                              && starts_key_assignment ~crossed_line_break:false
                                   raw val_start
                            then loop val_start
                            else begin
                              let val_end =
                                scan_while raw is_unquoted_val_char val_start
                              in
                              if val_end = val_start then loop val_start
                              else
                                let first_tok =
                                  String.sub raw val_start (val_end - val_start)
                                in
                                if is_http_auth_scheme first_tok then begin
                                  let ws_end = scan_sep_ws raw val_end in
                                  if ws_end > val_end && ws_end < len then begin
                                    let wc = String.unsafe_get raw ws_end in
                                    if Char.equal wc '"' || Char.equal wc '\''
                                    then begin
                                      let b = ensure_buf val_start in
                                      Buffer.add_string b first_tok;
                                      Buffer.add_char b ' ';
                                      let next_i = scan_quoted b ws_end in
                                      flushed := next_i;
                                      loop next_i
                                    end
                                    else
                                      let cred_end =
                                        scan_while raw is_unquoted_val_char
                                          ws_end
                                      in
                                      if cred_end > ws_end then begin
                                        let b = ensure_buf val_start in
                                        Buffer.add_string b first_tok;
                                        Buffer.add_char b ' ';
                                        Buffer.add_string b replacement;
                                        flushed := cred_end;
                                        loop cred_end
                                      end
                                      else begin
                                        let b = ensure_buf val_start in
                                        Buffer.add_string b replacement;
                                        flushed := val_end;
                                        loop val_end
                                      end
                                  end
                                  else begin
                                    let b = ensure_buf val_start in
                                    Buffer.add_string b replacement;
                                    flushed := val_end;
                                    loop val_end
                                  end
                                end
                                else begin
                                  let b = ensure_buf val_start in
                                  Buffer.add_string b replacement;
                                  flushed := val_end;
                                  loop val_end
                                end
                            end
                    end
                    else loop key_end
                  else loop key_end
              end
              else loop (i + 1))
  in
  loop 0;
  let scrubbed =
    match !buf_ref with
    | None -> raw
    | Some b ->
        if len > !flushed then
          Buffer.add_substring b raw !flushed (len - !flushed);
        Buffer.contents b
  in
  Secret_patterns.redact_structural_values ~replacement scrubbed

let scrub_secrets_in_text raw =
  scrub_secrets_in_text_with ~replacement:"[redacted]" raw

let prompt_diff_rows ~width ~lang ~selected_block diff =
  if width <= 0 then []
  else
    Keeper_context_store.prompt_diff_lines ~lang ~selected_block diff
    |> List.concat_map (fun (tone, gutter, text) ->
           let text = scrub_secrets_in_text text in
           let text = String.map (function '\t' | '\r' | '\n' -> ' ' | c -> c) text in
           let indent = String.length gutter in
           if indent = 0 || indent + 2 > width then
             Grapheme.wrap_line ~width (gutter ^ text)
             |> List.map (fun row -> (tone, row))
           else
             let continuation = String.make indent ' ' in
             Grapheme.wrap_line ~width:(width - indent) text
             |> List.mapi (fun i row ->
                    (tone, (if i = 0 then gutter else continuation) ^ row)))

let rec scrub_json_secrets (j : Yojson.Safe.t) : Yojson.Safe.t =
  match j with
  | `String s -> `String (scrub_secrets_in_text s)
  | `List xs -> `List (List.map scrub_json_secrets xs)
  | `Assoc kvs ->
      `Assoc
        (List.map
           (fun (k, v) ->
             if Secret_key_name.is_secret k then (k, v)
             else (k, scrub_json_secrets v))
           kvs)
  | (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _) as leaf -> leaf
