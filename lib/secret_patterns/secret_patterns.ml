(** Uses [Re], which is thread-safe, and not [Str]. *)

(* HTTP headers whose value is a credential. A name that ends in another comes
   before it. *)
let authorization_headers = [ "proxy-authorization"; "authorization" ]

let key_header_names =
  [ "x-goog-api-key"
  ; "x-auth-token"
  ; "x-api-key"
  ; "api-key"
  ]

let sensitive_header_names = key_header_names @ authorization_headers @ [ "set-cookie"; "cookie" ]

(* Headers of an authentication exchange. A digest or a mutual one puts nonces
   and proofs in them; a [WWW-Authenticate] in a text also says why a request
   was refused, so [redact_text] leaves the line. *)
let challenge_header_names =
  [ "www-authenticate"
  ; "proxy-authenticate"
  ; "authentication-info"
  ; "proxy-authentication-info"
  ]

let sensitive_field_names =
  [ "access_key"
  ; "access_key_id"
  ; "access_token"
  ; "api_key"
  ; "api_secret"
  ; "api_token"
  ; "apikey"
  ; "auth_token"
  ; "bearer_token"
  ; "client_secret"
  ; "credential"
  ; "credentials"
  ; "id_token"
  ; "passphrase"
  ; "password"
  ; "passwd"
  ; "private_key"
  ; "refresh_token"
  ; "secret"
  ; "secret_access_key"
  ; "secret_key"
  ; "secretaccesskey"
  ; "session_token"
  ; "token"
  ]

let names_one_of lists name =
  let lower = String.lowercase_ascii (String.trim name) in
  List.exists (List.exists (String.equal lower)) lists

let is_key_header_name = names_one_of [ key_header_names ]

let is_sensitive_header_name =
  names_one_of [ sensitive_header_names; challenge_header_names ]

let is_sensitive_key =
  names_one_of [ sensitive_header_names; challenge_header_names; sensitive_field_names ]

let find_substring ~haystack ~needle =
  let hay_len = String.length haystack in
  let needle_len = String.length needle in
  if needle_len = 0 then Some 0
  else if needle_len > hay_len then None
  else
    let first = needle.[0] in
    let last = hay_len - needle_len in
    let rec match_tail i j =
      if j = needle_len then true
      else if Char.equal haystack.[i + j] needle.[j] then match_tail i (j + 1)
      else false
    in
    let rec loop i =
      if i > last then None
      else
        match String.index_from_opt haystack i first with
        | None -> None
        | Some hit ->
            if hit > last then None
            else if needle_len = 1 || match_tail hit 1 then Some hit
            else loop (hit + 1)
    in
    loop 0

let contains_substring ~haystack ~needle =
  Option.is_some (find_substring ~haystack ~needle)

let split_identifier_words s =
  String.split_on_char '-' s
  |> List.concat_map (String.split_on_char '_')
  |> List.filter (fun seg -> not (String.equal seg ""))

let normalize_key_separators s =
  String.map (function '-' -> '_' | c -> c) s

(* Non-secret configuration keys whose name happens to include the word [key]. *)
let safe_non_secret_config_key_names =
  [ "primary_key"
  ; "sort_key"
  ; "foreign_key"
  ; "partition_key"
  ; "cache_key"
  ; "routing_key"
  ; "group_key"
  ; "sharding_key"
  ; "idempotency_key"
  ; "dedup_key"
  ; "label_key"
  ; "tag_key"
  ; "metric_key"
  ; "full_key"
  ; "table_key"
  ; "key_name"
  ; "key_type"
  ; "key_id"
  ; "public_key"
  ]

let non_secret_config_reference_suffixes =
  [ "_env"; "-env"; "_file"; "-file"; "_path"; "-path" ]

let sensitive_config_substrings =
  [ "api_key"
  ; "api-key"
  ; "secret"
  ; "password"
  ; "passwd"
  ; "token"
  ; "private_key"
  ; "private-key"
  ; "credential"
  ; "authorization"
  ; "cookie"
  ; "hmac"
  ]

let sensitive_config_words =
  [ "auth"; "authn"; "authz"; "sig"; "signature" ]

let sensitive_config_key_words =
  [ "key"; "apikey"; "passkey" ]

let sensitive_config_session_names =
  [ "session_id"
  ; "session_key"
  ; "session_token"
  ; "session_secret"
  ; "session_cookie"
  ]

let is_sensitive_config_key key =
  let lc = String.lowercase_ascii (String.trim key) in
  if
    List.exists
      (fun suffix -> String.ends_with ~suffix lc)
      non_secret_config_reference_suffixes
  then false
  else
    let words = split_identifier_words lc in
    let norm = normalize_key_separators lc in
    let has_secret_key_word =
      List.exists (fun word -> List.mem word words) sensitive_config_key_words
      && not (List.mem norm safe_non_secret_config_key_names)
    in
    let has_secret_session =
      String.equal lc "session"
      || String.starts_with ~prefix:"x-session" lc
      || String.starts_with ~prefix:"x_session" lc
      || String.ends_with ~suffix:"_session" lc
      || String.ends_with ~suffix:"-session" lc
      || List.mem norm sensitive_config_session_names
    in
    is_sensitive_key lc
    || List.exists
         (fun needle -> contains_substring ~haystack:lc ~needle)
         sensitive_config_substrings
    || List.exists (fun word -> List.mem word words) sensitive_config_words
    || has_secret_key_word
    || has_secret_session
    || String.equal lc "pat"
    || String.ends_with ~suffix:"_pat" lc
    || String.ends_with ~suffix:"-pat" lc
    || String.equal lc "bearer"

let credential_shaped_scalar_key_markers =
  [ "token"
  ; "secret"
  ; "password"
  ; "passwd"
  ; "credential"
  ; "passphrase"
  ; "key"
  ; "auth"
  ; "bearer"
  ; "cookie"
  ; "session"
  ; "signature"
  ]

let is_credential_shaped_scalar_key key =
  let lower = String.lowercase_ascii key in
  List.exists
    (fun needle -> contains_substring ~haystack:lower ~needle)
    credential_shaped_scalar_key_markers

let sensitive_cli_flags =
  [ "--token"
  ; "--password"
  ; "--passwd"
  ; "--auth-token"
  ; "--api-key"
  ; "--secret"
  ; "--apikey"
  ; "--client-secret"
  ]

(* Every entry of [sensitive_cli_flags] must have its equals-form covered here:
   a flat CLI word like [--secret=abc] is not matched by whole-word flag checks.
   [secret=] covers [--secret=] and [--client-secret=]; [token=] covers
   [--token=] and [--auth-token=]; [access_key=] covers AWS_SECRET_ACCESS_KEY
   and AWS_ACCESS_KEY assignments; [access_key_id=] covers AWS_ACCESS_KEY_ID. *)
let sensitive_cli_assignment_markers =
  [ ":_authtoken="
  ; "_authtoken="
  ; "token="
  ; "password="
  ; "passwd="
  ; "api-key="
  ; "secret="
  ; "apikey="
  ; "api_key="
  ; "access_key="
  ; "access_key_id="
  ; "bearer_token_bedrock="
  ]

let redact_inline_secret_assignment token =
  (* Markers are lowercase; the match runs against a lowercased copy so
     [TOKEN=] and [Password=] redact like [token=], while the kept prefix
     is spliced from the token as it came. The copy is rebuilt per marker
     because an earlier marker may already have shortened the token. *)
  let redact_after token marker =
    match find_substring ~haystack:(String.lowercase_ascii token) ~needle:marker with
    | Some idx -> String.sub token 0 (idx + String.length marker) ^ "[REDACTED]"
    | None -> token
  in
  List.fold_left redact_after token sensitive_cli_assignment_markers

let command_has_sensitive_cli_marker cmd =
  let lower = String.lowercase_ascii cmd in
  List.exists
    (fun flag -> contains_substring ~haystack:lower ~needle:flag)
    sensitive_cli_flags
  || List.exists
       (fun marker -> contains_substring ~haystack:lower ~needle:marker)
       sensitive_cli_assignment_markers

(** [://user:password@] in a URL.

    The user and the password sit in the URL's authority, which ends at the
    first [/], [?] or [#], and they are written in the characters RFC 3986
    section 3.2.1 gives userinfo. An [@] later in the path or the query is
    therefore not a credential separator: [https://cdn.example/npm/pkg@1.2.3]
    and [https://example.com/a?mail=me@example.com] are left as they are. A
    user with no password ([ssh://git@host]) names an account and is left
    too. The password may hold [:] and [@]; the match runs to the last [@] of
    the authority, where a URL parser splits userinfo from the host. *)
let url_credential =
  let userinfo_char extra =
    Re.alt
      [ Re.rg 'a' 'z'; Re.rg 'A' 'Z'; Re.rg '0' '9'; Re.set ("-._~%!$&'()*+,;=" ^ extra) ]
  in
  Re.seq
    [ Re.str "://"; Re.rep (userinfo_char ""); Re.char ':'; Re.rep1 (userinfo_char ":@")
    ; Re.char '@' ]

let url_credential_re = Re.compile url_credential

(** Common secret-bearing value patterns — structural prefixes only.

    Each pattern identifies a secret by its *structure* (a known prefix family
    or the [://user:pass@] URL shape), not by a length heuristic. A generic
    "20+ alphanumeric run" matcher is deliberately absent: it would classify
    ordinary identifiers (keeper names, commit hashes, task ids) as secrets by
    length alone, erasing them from observability fields, while every real
    prefix it would catch is already matched here in one shot (e.g.
    [sk-proj-...] via the [sk-] body below). Known secret *values* loaded from
    the environment remain
    redacted exactly by {!Keeper_secret_redaction}, which does not rely on this
    heuristic.

    Specific prefix regexes are hoisted to module level so they are compiled
    once at init, not rebuilt on every [redact_text] call. [Re] is thread-safe
    (see file header), so sharing compiled regexes across fibers/domains is
    safe — [url_credential_re] already does this. *)

(* The letters and digits of a token's own body. [Re.alnum] also holds the
   Latin-1 letters: it took the first byte of a character written in UTF-8
   right behind a token (an ellipsis, a Korean particle) and left the rest of
   it, so the text around the mask was no longer UTF-8. *)
let ascii_alnum = Re.alt [ Re.rg 'a' 'z'; Re.rg 'A' 'Z'; Re.rg '0' '9' ]

let sk_prefixes = [ "sk-" ]
let sk = Re.seq [Re.bow; Re.alt (List.map Re.str sk_prefixes); Re.rep1 (Re.alt [ascii_alnum; Re.set "_-"])]
let sk_re = Re.compile sk

let stripe_key_prefixes = [ "sk_live_"; "sk_test_"; "rk_live_" ]

let stripe_key =
  Re.seq
    [ Re.bow
    ; Re.alt (List.map Re.str stripe_key_prefixes)
    ; Re.rep1 (Re.alt [ ascii_alnum; Re.char '_' ])
    ]
let stripe_key_re = Re.compile stripe_key

let awsakia = Re.seq [Re.bow; Re.str "AKIA"; Re.repn ascii_alnum 16 (Some 16); Re.eow]
let awsakia_re = Re.compile awsakia

(* AWS STS temporary access keys start with ASIA followed by 16 uppercase
   alphanumeric characters. Requiring uppercase + exact length + word boundary
   prevents false positives on ordinary words/timezones like "ASIAN" or
   "ASIA/SEOUL". *)
let awsasia =
  Re.seq
    [ Re.bow
    ; Re.str "ASIA"
    ; Re.repn (Re.alt [ Re.rg 'A' 'Z'; Re.rg '0' '9' ]) 16 (Some 16)
    ; Re.eow
    ]
let awsasia_re = Re.compile awsasia

let slack_token_prefixes = [ "xoxb-"; "xoxp-"; "xoxa-"; "xoxr-"; "xoxs-" ]

let slack_token =
  Re.seq
    [ Re.bow
    ; Re.alt (List.map Re.str slack_token_prefixes)
    ; Re.rep1 (Re.alt [ ascii_alnum; Re.set "_-" ])
    ]
let slack_token_re = Re.compile slack_token

(* GitHub token prefixes, per the official token-format table
   (docs.github.com "About authentication to GitHub", checked 2026-08-17):
   [ghp_] classic PAT, [github_pat_] fine-grained PAT, [gho_] OAuth access
   token, [ghu_] GitHub App user token, [ghs_] App installation token,
   [ghr_] App refresh token.

   The body includes [.] and [-] besides [alnum]/[_] because the stateless
   installation-token format ([ghs_APPID_JWT], staged rollout from
   2026-04-27) embeds a JWT: without [.] in the body the match would stop at
   the first dot and leave the JWT payload and signature bytes visible.
   Lengths are deliberately unconstrained — GitHub documents the 40-char
   assumption as already broken by the stateless format, and a masking layer
   must not leak a token because it is longer or shorter than expected. *)
let github_token_prefixes =
  [ "github_pat_"
  ; "ghp_"
  ; "gho_"
  ; "ghu_"
  ; "ghs_"
  ; "ghr_"
  ]

let github_token =
  Re.seq
    [ Re.bow
    ; Re.alt (List.map Re.str github_token_prefixes)
    ; Re.rep1 (Re.alt [ ascii_alnum; Re.set "_-." ])
    ]

let github_token_re = Re.compile github_token

(* The credentials MASC issues, each [<prefix><id>.<64-hex>]. The tokens are
   drawn in [lib/auth/authz_credential_token.ml], which reads its prefixes
   here. *)
let masc_pat_prefix = "mpat_"
let masc_service_credential_prefix = "msvc_"
let masc_player_credential_prefix = "mplay_"

let masc_credential_prefixes =
  [ masc_pat_prefix; masc_service_credential_prefix; masc_player_credential_prefix ]

let masc_credential_token =
  Re.seq
    [ Re.bow
    ; Re.alt (List.map Re.str masc_credential_prefixes)
    ; Re.rep1 (Re.alt [ ascii_alnum; Re.set "_-." ])
    ]

let masc_credential_token_re = Re.compile masc_credential_token

let bearer_scheme = "bearer"

let bearer_symbols = Re.set "-._~+/"
let bearer_body = Re.alt [ ascii_alnum; bearer_symbols ]

let bearer_prefix =
  Re.seq [ Re.no_case (Re.str bearer_scheme); Re.rep1 (Re.set " \t") ]

(* RFC 6750 section 2.1 allows credentials without a digit. Headers give
   an explicit context. In other JSON text, only leave a plain word
   followed by more prose visible, as in "Bearer authentication header". *)
let bearer_value_re =
  let credential = Re.seq [ bearer_prefix; Re.rep1 bearer_body; Re.rep (Re.char '=') ] in
  let header =
    Re.seq
      [ Re.bow
      ; Re.no_case (Re.alt (List.map Re.str authorization_headers))
      ; Re.char ':'
      ; Re.rep (Re.set " \t")
      ; credential
      ]
  in
  let delimited =
    Re.seq [ Re.bow; credential; Re.alt [ Re.eos; Re.compl [ bearer_body; Re.set " \t=" ] ] ]
  in
  let mixed =
    Re.seq
      [ Re.bow
      ; bearer_prefix
      ; Re.alt [ Re.seq [ Re.rep ascii_alnum; bearer_symbols ]
               ; Re.seq [ Re.rep1 ascii_alnum; Re.char '=' ] ]
      ]
  in
  Re.compile (Re.alt [ header; delimited; mixed ])

(* In running prose the digit distinguishes a likely token from words
   such as "Send a Bearer authentication header". Group 1 stays visible. *)
let bearer_token =
  Re.seq
    [ Re.group (Re.seq [ Re.bow; bearer_prefix ])
    ; Re.rep bearer_body
    ; Re.rg '0' '9'
    ; Re.rep (Re.alt [ bearer_body; Re.char '=' ])
    ]

let bearer_token_re = Re.compile bearer_token

(** A PEM private key block, header to footer.

    This was a hand-written substring scan that allocated a fresh
    [String.sub] at every byte position it tested -- 27 bytes copied per
    position, per marker, per message. Measured 2026-09-05 on this fleet it
    was the single largest allocation source in the server, 586 MB in thirty
    seconds, and it had matched nothing: the store holds no PEM block at all.
    Every other agent framework that redacts these does it with one regular
    expression; Hermes Agent's redactor is the same shape as the line below.

    The key type is a character class rather than the two literals the scan
    carried, so EC, DSA, OPENSSH and ENCRYPTED blocks are covered too. The
    old pair list would have let those through.

    An unterminated block still redacts to the end of the string. The scan
    did that by dropping the remainder once it had seen a header with no
    footer, and a block whose footer is missing because the text was
    truncated is exactly when leaking the body would be worst. *)
let pem_header_or_footer word =
  Re.seq
    [ Re.str "-----"
    ; Re.no_case (Re.str word)
    ; Re.rep (Re.no_case (Re.set "ABCDEFGHIJKLMNOPQRSTUVWXYZ "))
    ; Re.no_case (Re.str "PRIVATE KEY")
    ; Re.str "-----"
    ]

let pem_begin_re = Re.compile (pem_header_or_footer "BEGIN ")
let pem_end_re = Re.compile (pem_header_or_footer "END ")

let pem_private_key_re =
  Re.compile
    (Re.seq
       [ pem_header_or_footer "BEGIN "
       ; Re.alt
           [ Re.seq [ Re.non_greedy (Re.rep Re.any); pem_header_or_footer "END " ]
           ; Re.rep Re.any
           ]
       ])
;;

type source_span = { first_byte : int; past_byte : int }

type source_piece =
  | Copied of { source : source_span; text : string }
  | Masked of { source : source_span; replacement : string }

let source_of_piece = function
  | Copied { source; _ } | Masked { source; _ } -> source

let text_of_piece = function
  | Copied { text; _ } -> text
  | Masked { replacement; _ } -> replacement

let render_pieces pieces = String.concat "" (List.map text_of_piece pieces)

let copied_text text =
  if String.equal text "" then []
  else [ Copied { source = { first_byte = 0; past_byte = String.length text }; text } ]

(* Slice by the current output coordinates, retaining the original input
   coordinates. A later masking pass may match part of an earlier replacement;
   every such part still belongs to that replacement's entire source range. *)
let part_of_piece piece ~first ~past =
  if first = 0 && past = String.length (text_of_piece piece)
  then piece
  else (
    match piece with
    | Copied { source; text } ->
      Copied
        { source =
            { first_byte = source.first_byte + first; past_byte = source.first_byte + past }
        ; text = String.sub text first (past - first)
        }
    | Masked { source; replacement } ->
      Masked { source; replacement = String.sub replacement first (past - first) })

(* Output that is not taken yet: the pieces, and how much of the first one is
   taken. The rest of a piece is not copied for each match in it, or a log full of
   headers takes four times as long for twice the text. *)
type output = { taken : int; pieces : source_piece list }

let take_output length output =
  let rec take reversed remaining { taken; pieces } =
    if remaining = 0 then List.rev reversed, { taken; pieces }
    else match pieces with
      | [] -> invalid_arg "Secret_patterns.take_output: invalid mapped range"
      | piece :: rest ->
          let size = String.length (text_of_piece piece) in
          let past = min size (taken + remaining) in
          take
            (part_of_piece piece ~first:taken ~past :: reversed)
            (remaining - (past - taken))
            (if past = size then { taken = 0; pieces = rest } else { taken = past; pieces })
  in
  take [] length output

let remaining_pieces { taken; pieces } =
  match pieces with
  | [] -> []
  | piece :: rest ->
      part_of_piece piece ~first:taken ~past:(String.length (text_of_piece piece)) :: rest

(* Splitting an earlier replacement can leave adjacent output pieces that own
   overlapping source ranges. Coalesce those into one actual replacement,
   preserving its final output verbatim and giving each source byte one owner. *)
let normalize_pieces pieces =
  List.fold_left
    (fun reversed piece -> match reversed with
       | previous :: rest
         when (source_of_piece previous).past_byte > (source_of_piece piece).first_byte ->
           let left = source_of_piece previous and right = source_of_piece piece in
           Masked
             { source = { first_byte = min left.first_byte right.first_byte;
                          past_byte = max left.past_byte right.past_byte }
             ; replacement = text_of_piece previous ^ text_of_piece piece
             } :: rest
       | _ -> piece :: reversed)
    [] pieces
  |> List.rev

(* [Re.bow] and [Re.eow] count the Latin-1 letters as word characters. Read
   that way, nearly every byte that starts a character outside ASCII is a
   letter, and so are three of the bytes that can end one. A token written
   right against such a character (a Korean particle behind it, a syllable in
   front of it) had no boundary on that side and stayed in the open. The
   structural patterns are therefore matched on this reading of the text,
   where a byte outside ASCII is always the same non-word byte. It is as long
   as the text, so the offsets of a match are the text's own. No structural
   pattern names a byte outside ASCII. A PEM block has no word boundary and is
   found the same on either. *)
let is_ascii c = Char.code c < 0x80
let non_word_byte = '\x80'

let with_ascii_words text =
  if String.for_all is_ascii text then text
  else String.map (fun c -> if is_ascii c then c else non_word_byte) text

(* [spans] are half-open byte ranges of the rendered [pieces], in order and
   apart from each other. *)
let replace_spans ?(replacement = "[REDACTED]") spans pieces =
  match spans with
  | [] -> pieces
  | _ :: _ ->
  let reversed, remaining, _ =
    List.fold_left
      (fun (reversed, remaining, position) (first, past) ->
         if first = past then reversed, remaining, position
         else
           let copied, remaining = take_output (first - position) remaining in
           let matched, remaining = take_output (past - first) remaining in
           match matched with
           | [] -> invalid_arg "Secret_patterns.replace_spans: empty match range"
           | first_piece :: rest ->
               let source = List.fold_left (fun source piece ->
                 let next = source_of_piece piece in
                 { first_byte = min source.first_byte next.first_byte;
                   past_byte = max source.past_byte next.past_byte })
                   (source_of_piece first_piece) rest in
               let masked = Masked { source; replacement } in
               masked :: List.rev_append copied reversed, remaining, past)
      ([], { taken = 0; pieces }, 0) spans
  in
  normalize_pieces (List.rev_append reversed (remaining_pieces remaining))

let replace_groups ?replacement ?prefix_group matches pieces =
  let span group =
    let first, past = Re.Group.offset group 0 in
    match prefix_group with
    | None -> first, past
    | Some index -> Re.Group.stop group index, past
  in
  replace_spans ?replacement (List.map span matches) pieces

let replace_matches ?replacement pattern pieces =
  replace_groups ?replacement
    (Re.all pattern (with_ascii_words (render_pieces pieces)))
    pieces

let mask_matches pattern pieces =
  replace_groups (Re.all pattern (render_pieces pieces)) pieces

(* A value may hold bytes outside ASCII, so it is looked for in the text as it
   came. *)
let mask_value value pieces =
  let past_value first = first + String.length value in
  let spans =
    String.find_all ~sub:value
      (fun first spans -> (first, past_value first) :: spans)
      (render_pieces pieces) []
  in
  replace_spans (List.rev spans) pieces

(** Common secret-bearing value patterns. Specific prefixes are listed before
    any generic matcher so short, well-known tokens are not missed when they
    are embedded inside larger strings.

    Each prefix literal is anchored at a word boundary ([Re.bow]) so a
    word-internal substring is not mistaken for a key. Without the anchor, the
    [sk-] pattern matched the substring [sk-1234] inside the task id
    [task-1234] and redacted it to [ta\[REDACTED\]], destroying diagnostic
    identifiers in error previews (and any other observability field carrying a
    [task-XXXX] reference). [bow] rejects that match because [sk-] is preceded
    by the identifier char 'a'. [Re.bow]/[eow] are zero-width assertions, so
    [Re.replace_string] preserves the boundary character (=, space, quote)
    automatically. The [sk-] body allows [-] and [_]: Anthropic and OpenAI
    project keys are written with both, and a body that ended at one of them
    left the rest of the key in the open behind the mask. [AKIA]/[ASIA] are
    anchored at both ends so a 17-char run is not truncated to its first 16 chars. *)
let secret_res =
  [ url_credential_re
  ; sk_re
  ; stripe_key_re
  ; awsakia_re
  ; awsasia_re
  ; github_token_re
  ; slack_token_re
  ; masc_credential_token_re
  ]

let mask_tokens ?replacement pieces =
  let bearers = Re.all bearer_token_re (with_ascii_words (render_pieces pieces)) in
  List.fold_left
    (fun pieces pattern -> replace_matches ?replacement pattern pieces)
    (replace_groups ?replacement ~prefix_group:1 bearers pieces)
    secret_res

(* A text matches [Re.alt] of the patterns exactly when it matches one of them,
   and a replacement pass that finds no match returns its input. So when this
   scan finds nothing, every pass of [mask_tokens] would leave the text as it
   is, and [redact_text] skips them: one scan for the text that carries no
   secret. When the scan finds a match the passes run in their order. *)
let any_secret =
  Re.alt
    [ bearer_token
    ; url_credential
    ; sk
    ; stripe_key
    ; awsakia
    ; awsasia
    ; github_token
    ; slack_token
    ; masc_credential_token
    ]

let any_secret_re = Re.compile any_secret

let has_any_secret text = Re.execp any_secret_re (with_ascii_words text)

(* Sensitive HTTP headers: field name, colon, and the rest of the line. The
   name and colon stay; the value is replaced. *)
let horizontal_space = Re.rep (Re.set " \t")

let sensitive_header_name =
  Re.seq
    [ Re.bow
    ; Re.no_case (Re.alt (List.map Re.str sensitive_header_names))
    ; horizontal_space
    ; Re.char ':'
    ; horizontal_space
    ]

let sensitive_header =
  Re.seq [ Re.group sensitive_header_name; Re.rep1 (Re.compl [ Re.set "\r\n" ]) ]

let sensitive_header_name_re = Re.compile sensitive_header_name

let find_header_name text =
  Re.exec_opt sensitive_header_name_re (with_ascii_words text)
  |> Option.map (fun found -> Re.Group.offset found 0)

let sensitive_header_re = Re.compile sensitive_header

(* A named header can carry an ordinary-looking word. A bare Bearer
   scheme has no credential yet. Only the display check leaves it visible. *)
let has_sensitive_header_value text =
  let carries_value matched =
    let first, start = Re.Group.offset matched 1 in
    let value = String.sub text start (Re.Group.stop matched 0 - start) |> String.trim in
    match value with
    | "" | "[REDACTED]" -> false
    | _ when String.equal (String.lowercase_ascii value) bearer_scheme ->
      let prefix = String.sub text first (start - first) in
      (match String.index_opt prefix ':' with
       | None -> true
       | Some colon ->
         let name = String.sub prefix 0 colon |> String.trim |> String.lowercase_ascii in
         not (List.mem name authorization_headers))
    | _ -> true
  in
  String.contains text ':'
  && List.exists carries_value (Re.all sensitive_header_re (with_ascii_words text))
;;

(* The words behind the first [covered] bytes of [words], each with the space in front
   of it. None behind a word that is covered in part: what its other part opens is not
   read. *)
let rec words_behind covered = function
  | [] -> []
  | words when covered = 0 -> words
  | _ :: _ when covered < 0 -> []
  | word :: rest -> words_behind (covered - 1 - String.length word) rest

let words_behind_a_split_key word rest =
  let match_from_word re text =
    match Re.exec_opt re text with
    | Some found when Re.Group.start found 0 < String.length word ->
        Some (Re.Group.stop found 0)
    | Some _ | None -> None
  in
  let has_dashes word = contains_substring ~haystack:word ~needle:"-----" in
  (* No word inside a [BEGIN] line holds the five dashes, so the line is looked for
     up to the next word that does and not in the whole command. *)
  let rec up_to_dashes acc = function
    | [] -> List.rev acc
    | word :: _ when has_dashes word -> List.rev (word :: acc)
    | word :: rest -> up_to_dashes (word :: acc) rest
  in
  if not (has_dashes word)
  then None
  else
    match match_from_word pem_begin_re (String.concat " " (word :: up_to_dashes [] rest)) with
    | None -> None
    | Some _ ->
        let whole = String.concat " " (word :: rest) in
        (match match_from_word pem_private_key_re whole with
         | Some stop when stop > String.length word ->
             (* A header name in what is hidden opens a value that can go on behind the key. *)
             if Option.is_some (find_header_name (String.sub whole 0 stop))
             then Some []
             else Some (words_behind (stop - String.length word) rest)
         | Some _ | None -> None)

let rec words_behind_a_split_header word = function
  | blank :: rest when String.equal (String.trim blank) "" ->
      words_behind_a_split_header word rest
  | next :: _ when String.starts_with ~prefix:":" (String.trim next) ->
      (match find_header_name (word ^ " " ^ next) with
       | Some (start, _) when start < String.length word -> Some []
       | Some _ | None -> None)
  | _ :: _ | [] -> None

(* A header hides the rest also when it holds a value: the next word can go on with it,
   and nothing tells such a word from a plain one of the command. *)
let words_behind_a_split_secret word rest =
  if Option.is_some (find_header_name word)
  then Some []
  else
    match words_behind_a_split_key word rest with
    | Some _ as behind -> behind
    | None -> words_behind_a_split_header word rest

(* What any pass of [redact_pieces] masks: an unterminated PEM block is masked
   too, so its header alone decides. A text this scan does not match leaves
   every pass with its input, and most text is that: one scan for it instead
   of one for each kind. *)
let any_masked_re =
  Re.compile
    (Re.no_group (Re.alt [ pem_header_or_footer "BEGIN "; sensitive_header; any_secret ]))

let mask_each_kind pieces =
  let pieces = mask_matches pem_private_key_re pieces in
  let text = with_ascii_words (render_pieces pieces) in
  let headers = Re.all sensitive_header_re text in
  let pieces = replace_groups ~prefix_group:1 headers pieces in
  let text =
    match headers with
    | [] -> text
    | _ :: _ -> with_ascii_words (render_pieces pieces)
  in
  if Re.execp any_secret_re text then mask_tokens pieces else pieces

let redact_pieces pieces =
  if Re.execp any_masked_re (with_ascii_words (render_pieces pieces))
  then mask_each_kind pieces
  else pieces

(* Synthetic word-character lookbehind used by incremental stream redaction.
   ['_'] is classified as a word char by [Re.Category.from_char], and no
   structural pattern starts with ['_'], so the 1-byte sentinel at [-1..0)
   always survives untouched as the first byte of the first [Copied] piece. *)
let redact_pieces_with_lookbehind ~prev_ended_word pieces =
  match prev_ended_word, pieces with
  | false, _ | true, [] -> redact_pieces pieces
  | true, _ :: _ ->
      let sentinel = Copied { source = { first_byte = -1; past_byte = 0 }; text = "_" } in
      match redact_pieces (sentinel :: pieces) with
      | Copied { source = { first_byte = -1; past_byte = 0 }; text = "_" } :: rest -> rest
      | Copied { source = { first_byte = -1; past_byte }; text } :: rest
        when past_byte > 0 && String.length text > 1 && Char.equal text.[0] '_' ->
          Copied
            { source = { first_byte = 0; past_byte }
            ; text = String.sub text 1 (String.length text - 1)
            }
          :: rest
      | [] | (Copied _ | Masked _) :: _ ->
          invalid_arg
            "Secret_patterns.redact_pieces_with_lookbehind: synthetic prefix consumed"

(* Exact match to [ascii_alnum], the body of the token patterns. *)
let is_ascii_alnum = function
  | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' -> true
  | _ -> false

(* What [Re.bow] and [Re.eow] count as a word character on the reading of
   [with_ascii_words], so the decisions of the stream agree with the masks. *)
let is_word_char c = Char.equal c '_' || is_ascii_alnum c

let is_sk_body c = is_ascii_alnum c || Char.equal c '-' || Char.equal c '_'
let is_stripe_body c = is_ascii_alnum c || Char.equal c '_'
let is_token_dot_body c =
  is_ascii_alnum c || Char.equal c '_' || Char.equal c '-' || Char.equal c '.'
let is_bearer_body c =
  is_ascii_alnum c
  || (match c with
      | '-' | '.' | '_' | '~' | '+' | '/' -> true
      | _ -> false)
let is_bearer_continuation c = is_bearer_body c || Char.equal c '='
let is_upper_ascii_alnum = function
  | 'A' .. 'Z' | '0' .. '9' -> true
  | _ -> false

let is_url_userinfo_base = function
  | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9'
  | '-' | '.' | '_' | '~' | '%' | '!' | '$' | '&' | '\'' | '(' | ')'
  | '*' | '+' | ',' | ';' | '=' -> true
  | _ -> false

let is_pem_label_char = function
  | 'A' .. 'Z' | 'a' .. 'z' | ' ' -> true
  | _ -> false

let exact_prefix_at s ~start ~len target =
  let tlen = String.length target in
  let n = min (len - start) tlen in
  let rec loop k =
    k = n || (Char.equal s.[start + k] target.[k] && loop (k + 1))
  in
  loop 0

let ci_prefix_at s ~start ~len target =
  let tlen = String.length target in
  let n = min (len - start) tlen in
  let rec loop k =
    k = n
    || (Char.equal (Char.lowercase_ascii s.[start + k]) target.[k] && loop (k + 1))
  in
  loop 0

let ci_equal_at s ~start target =
  let tlen = String.length target in
  let rec loop k =
    k = tlen
    || (Char.equal (Char.lowercase_ascii s.[start + k]) target.[k] && loop (k + 1))
  in
  start >= 0 && start + tlen <= String.length s && loop 0

let five_dashes_at s k =
  k + 5 <= String.length s
  && Char.equal s.[k] '-'
  && Char.equal s.[k + 1] '-'
  && Char.equal s.[k + 2] '-'
  && Char.equal s.[k + 3] '-'
  && Char.equal s.[k + 4] '-'

let all_chars_match s ~start ~len pred =
  let rec loop k = k >= len || (pred s.[k] && loop (k + 1)) in
  loop start

let has_unclosed_pem_block s =
  let len = String.length s in
  let rec loop pos =
    if pos >= len then false
    else
      match Re.exec_opt ~pos pem_begin_re s with
      | None -> false
      | Some begin_group ->
          let body_start = Re.Group.stop begin_group 0 in
          match Re.exec_opt ~pos:body_start pem_end_re s with
          | None -> true
          | Some end_group -> loop (Re.Group.stop end_group 0)
  in
  loop 0

let find_pem_footer_end s =
  match Re.exec_opt pem_end_re s with
  | None -> None
  | Some group -> Some (Re.Group.stop group 0)

let pem_holds_at s ~start ~len =
  if not (Char.equal s.[start] '-') then false
  else
    let begin_lit = "-----begin " in
    let begin_len = String.length begin_lit in
    let rem = len - start in
    if rem <= begin_len then ci_prefix_at s ~start ~len begin_lit
    else if not (ci_prefix_at s ~start ~len begin_lit) then false
    else
      let label_start = start + begin_len in
      let rec scan_label k =
        if k >= len then true
        else if is_pem_label_char s.[k] then scan_label (k + 1)
        else if Char.equal s.[k] '-' then
          let key_lit = "private key" in
          let key_len = String.length key_lit in
          if k - label_start < key_len
             || not (ci_equal_at s ~start:(k - key_len) key_lit)
          then false
          else
            let tail = len - k in
            if tail < 5 then all_chars_match s ~start:k ~len (Char.equal '-')
            else if five_dashes_at s k then
              Option.is_none (Re.exec_opt ~pos:(k + 5) pem_end_re s)
            else false
        else false
      in
      scan_label label_start

let url_credential_holds_at s ~start ~len =
  if not (Char.equal s.[start] ':') then false
  else
    let rem = len - start in
    if rem = 1 then true
    else if rem = 2 then Char.equal s.[start + 1] '/'
    else if Char.equal s.[start + 1] '/' && Char.equal s.[start + 2] '/' then
      let rec scan k seen_colon =
        if k >= len then true
        else
          let c = s.[k] in
          if seen_colon then
            if is_url_userinfo_base c || Char.equal c ':' || Char.equal c '@'
            then scan (k + 1) true
            else false
          else if Char.equal c ':' then scan (k + 1) true
          else if is_url_userinfo_base c then scan (k + 1) false
          else false
      in
      scan (start + 3) false
    else false

let unbounded_prefix_holds_at ~is_body s ~start ~len prefix =
  let plen = String.length prefix in
  let rem = len - start in
  if rem <= plen then exact_prefix_at s ~start ~len prefix
  else exact_prefix_at s ~start ~len prefix
       && all_chars_match s ~start:(start + plen) ~len is_body

(* Fixed-length [Re.eow]-anchored AWS keys (4-byte prefix + 16-byte body):
   hold up through length 20 so the 21st byte (or stream end) decides [Re.eow]. *)
let fixed_aws_holds_at ~is_body ~prefix s ~start ~len =
  let plen = String.length prefix in
  let rem = len - start in
  if rem <= plen then exact_prefix_at s ~start ~len prefix
  else if rem <= plen + 16 then
    exact_prefix_at s ~start ~len prefix
    && all_chars_match s ~start:(start + plen) ~len is_body
  else false

let sensitive_header_holds_at s ~start ~len name =
  let nlen = String.length name in
  let rem = len - start in
  if rem <= nlen then ci_prefix_at s ~start ~len name
  else if not (ci_prefix_at s ~start ~len name) then false
  else
    let rec skip_hspace k =
      if k < len && (Char.equal s.[k] ' ' || Char.equal s.[k] '\t')
      then skip_hspace (k + 1)
      else k
    in
    let k = skip_hspace (start + nlen) in
    if k = len then true
    else if Char.equal s.[k] ':' then
      let rec no_newline j =
        j >= len
        || (not (Char.equal s.[j] '\r')
            && not (Char.equal s.[j] '\n')
            && no_newline (j + 1))
      in
      no_newline (k + 1)
    else false

(* [Bearer], the space behind it and every byte of a token, up to the end of
   the text: a digit still to come can make the word a token. *)
let bearer_holds_at s ~start ~len =
  let scheme_end = start + String.length bearer_scheme in
  if len <= scheme_end then ci_prefix_at s ~start ~len bearer_scheme
  else if not (ci_equal_at s ~start bearer_scheme) then false
  else
    let rec skip_hspace k =
      if k < len && (Char.equal s.[k] ' ' || Char.equal s.[k] '\t')
      then skip_hspace (k + 1)
      else k
    in
    let token = skip_hspace scheme_end in
    let rec extends k ~seen_digit =
      k = len
      ||
      match s.[k] with
      | '0' .. '9' -> extends (k + 1) ~seen_digit:true
      | '=' -> seen_digit && extends (k + 1) ~seen_digit
      | c -> is_bearer_body c && extends (k + 1) ~seen_digit
    in
    token > scheme_end && extends token ~seen_digit:false

let word_bounded_token_groups =
  [ sk_prefixes, is_sk_body
  ; stripe_key_prefixes, is_stripe_body
  ; slack_token_prefixes, is_sk_body
  ; github_token_prefixes, is_token_dot_body
  ; masc_credential_prefixes, is_token_dot_body
  ]

let word_pattern_start_table =
  let tbl = Array.make 256 false in
  let mark c = tbl.(Char.code c) <- true in
  List.iter
    (fun (prefixes, _) ->
       List.iter (fun p -> if String.length p > 0 then mark p.[0]) prefixes)
    word_bounded_token_groups;
  mark 'A';
  mark 'b';
  mark 'B';
  List.iter
    (fun name ->
       if String.length name > 0 then (
         mark (Char.lowercase_ascii name.[0]);
         mark (Char.uppercase_ascii name.[0])))
    sensitive_header_names;
  tbl

type stream_owner =
  | Sk_token_body
  | Stripe_token_body
  | Dotted_token_body
  | Bearer_token_body
  | Url_userinfo
  | Header_value

let stream_owner_continues owner c =
  match owner with
  | Sk_token_body -> is_sk_body c
  | Stripe_token_body -> is_stripe_body c
  | Dotted_token_body -> is_token_dot_body c
  | Bearer_token_body -> is_bearer_continuation c
  | Url_userinfo -> is_url_userinfo_base c || Char.equal c ':' || Char.equal c '@'
  | Header_value -> not (Char.equal c '\r' || Char.equal c '\n')

(* The owner of each entry of [word_bounded_token_groups], in the same order,
   with the same body predicate: [stream_owner_continues] of the owner is the
   group's [is_body]. *)
let word_bounded_token_owners =
  [ sk_prefixes, Sk_token_body
  ; stripe_key_prefixes, Stripe_token_body
  ; slack_token_prefixes, Sk_token_body
  ; github_token_prefixes, Dotted_token_body
  ; masc_credential_prefixes, Dotted_token_body
  ]

type stream_hold = { start : int; owner : stream_owner option }

(* [Some owner] when a non-PEM structural pattern starting at [start] can still
   be completed or extended by bytes appended after [s]. [owner] names the
   unbounded body that continues it; the fixed-length AWS keys have none. *)
let non_pem_hold_owner_at ~prev_ended_word s ~start ~len =
  let c = s.[start] in
  if Char.equal c ':' && url_credential_holds_at s ~start ~len then Some (Some Url_userinfo)
  else if not word_pattern_start_table.(Char.code c) then None
  else
    let at_bow =
      if start = 0 then not prev_ended_word
      else not (is_word_char s.[start - 1])
    in
    if not at_bow then None
    else
      match
        List.find_opt
          (fun (prefixes, owner) ->
             List.exists
               (unbounded_prefix_holds_at ~is_body:(stream_owner_continues owner) s ~start ~len)
               prefixes)
          word_bounded_token_owners
      with
      | Some (_, owner) -> Some (Some owner)
      | None ->
          if fixed_aws_holds_at ~is_body:is_ascii_alnum ~prefix:"AKIA" s ~start ~len
          || fixed_aws_holds_at ~is_body:is_upper_ascii_alnum ~prefix:"ASIA" s ~start ~len
          then Some None
          else if bearer_holds_at s ~start ~len then Some (Some Bearer_token_body)
          else if List.exists (sensitive_header_holds_at s ~start ~len) sensitive_header_names
          then Some (Some Header_value)
          else None

let first_stream_hold ~prev_ended_word s =
  let len = String.length s in
  let rec loop i =
    if i >= len then None
    else
      match non_pem_hold_owner_at ~prev_ended_word s ~start:i ~len with
      | Some owner -> Some { start = i; owner }
      | None -> loop (i + 1)
  in
  loop 0

let scan_non_pem_hold ~prev_ended_word s =
  match first_stream_hold ~prev_ended_word s with
  | Some { start; _ } -> start
  | None -> String.length s

let source_offset_of_rendered_pieces pieces rendered_offset =
  let rec walk rendered_pos = function
    | [] -> 0
    | piece :: rest ->
        let source, piece_len, is_masked =
          match piece with
          | Copied { source; text } -> source, String.length text, false
          | Masked { source; replacement } -> source, String.length replacement, true
        in
        if rendered_offset <= rendered_pos then source.first_byte
        else if rendered_offset < rendered_pos + piece_len then
          if is_masked then source.first_byte
          else source.first_byte + (rendered_offset - rendered_pos)
        else if rest = [] then source.past_byte
        else walk (rendered_pos + piece_len) rest
  in
  walk 0 pieces

let safe_stream_prefix_len ~prev_ended_word s =
  let len = String.length s in
  if len = 0 then 0
  else
    let rec scan_pem i =
      if i >= len then len
      else if Char.equal s.[i] '-' && pem_holds_at s ~start:i ~len then i
      else scan_pem (i + 1)
    in
    let pem_hold = scan_pem 0 in
    (* Pass 1 ([pem_private_key_re]) runs before Pass 2 ([sensitive_header_re])
       and collapses any closed PEM block's newlines into [[REDACTED]]. When a
       PEM block is already present in [s], scan the post-PEM text as well so a
       header enclosing a closed PEM block stays held until its real newline. *)
    let non_pem_hold =
      let raw_hold = scan_non_pem_hold ~prev_ended_word s in
      if Re.execp pem_private_key_re s then
        let after_pem = mask_matches pem_private_key_re (copied_text s) in
        let after_pem_rendered = render_pieces after_pem in
        let after_pem_hold =
          scan_non_pem_hold ~prev_ended_word after_pem_rendered
          |> source_offset_of_rendered_pieces after_pem
        in
        min raw_hold after_pem_hold
      else raw_hold
    in
    min pem_hold non_pem_hold

let cut_before_straddling_match ~prev_ended_word text cut =
  let len = String.length text in
  if cut <= 0 || cut >= len then max 0 (min cut len)
  else
    let scan_text, offset =
      if prev_ended_word then "_" ^ text, 1 else text, 0
    in
    let scan_text = with_ascii_words scan_text in
    let tighten_from_matches re acc =
      List.fold_left
        (fun acc group ->
           let first = Re.Group.start group 0 - offset in
           let past = Re.Group.stop group 0 - offset in
           if first < acc && past > acc then max 0 first else acc)
        acc
        (Re.all re scan_text)
    in
    let acc =
      cut
      |> tighten_from_matches pem_private_key_re
      |> tighten_from_matches sensitive_header_re
      |> fun acc ->
      if Re.execp any_secret_re scan_text
      then
        List.fold_left (fun acc re -> tighten_from_matches re acc) acc
          (bearer_token_re :: secret_res)
      else acc
    in
    let acc =
      List.fold_left
        (fun acc piece ->
           match piece with
           | Copied _ -> acc
           | Masked { source; _ } ->
               if source.first_byte < acc && source.past_byte > acc
               then min acc source.first_byte
               else acc)
        acc
        (redact_pieces_with_lookbehind ~prev_ended_word (copied_text text))
    in
    if acc <= 0 || acc >= len then acc
    else
      let prefix_scan = String.sub scan_text 0 (acc + offset) in
      let tighten_ending_at_cut re current =
        List.fold_left
          (fun current group ->
             let first = Re.Group.start group 0 - offset in
             let past = Re.Group.stop group 0 - offset in
             if first < current && past = current then max 0 first else current)
          current
          (Re.all re prefix_scan)
      in
      acc
      |> tighten_ending_at_cut awsakia_re
      |> tighten_ending_at_cut awsasia_re

let redact_text_mapped text = redact_pieces (copied_text text)
let redact_text text = render_pieces (redact_text_mapped text)

let url_query_secret_re =
  let secret_param =
    Re.alt
      [ Re.str "api_key"
      ; Re.str "api-key"
      ; Re.str "apikey"
      ; Re.str "access_key"
      ; Re.str "access-key"
      ; Re.str "access_token"
      ; Re.str "access-token"
      ; Re.str "auth_token"
      ; Re.str "auth-token"
      ; Re.str "refresh_token"
      ; Re.str "refresh-token"
      ; Re.str "id_token"
      ; Re.str "id-token"
      ; Re.str "session_token"
      ; Re.str "session-token"
      ; Re.str "session_id"
      ; Re.str "session-id"
      ; Re.str "bearer_token"
      ; Re.str "bearer-token"
      ; Re.str "signature"
      ; Re.str "password"
      ; Re.str "passwd"
      ; Re.str "secret"
      ; Re.str "session"
      ; Re.str "token"
      ; Re.str "auth"
      ; Re.str "hmac"
      ; Re.str "sig"
      ; Re.str "key"
      ]
  in
  Re.compile
    (Re.seq
       [ Re.group (Re.seq [ Re.set "?&"; Re.no_case secret_param; Re.char '=' ])
       ; Re.rep1 (Re.compl [ Re.set "&# \t\r\n\"'" ])
       ])
;;

let redact_url_query_secrets (text : string) : string =
  if not (String.contains text '?') && not (String.contains text '&')
  then text
  else
    Re.replace
      url_query_secret_re
      ~f:(fun g -> Re.Group.get g 1 ^ "[REDACTED]")
      text
;;

let redact_structural_values ?(replacement = "[REDACTED]") text =
  let pieces =
    replace_groups ~replacement (Re.all pem_private_key_re text) (copied_text text)
  in
  let pieces =
    if has_any_secret (render_pieces pieces) then mask_tokens ~replacement pieces else pieces
  in
  render_pieces pieces
;;

let has_secret_token_shape text =
  Re.execp pem_private_key_re text || has_any_secret text
  || Re.execp bearer_value_re (String.trim text)
;;

(* A key is text too: a map keyed by URL (registry [auths], remote lists)
   carries credentials in its keys, so the key's text is redacted like any
   string. Whether the value is masked whole is decided on the key as it came.
   Two keys that differ only in their secret redact to the same text; both
   members are kept, in order, so no value is dropped here — a reader that
   folds members by name sees the last one. *)
let redact_json_by ~masks_key ~on_string json =
  let rec redact = function
    | `String s -> `String (on_string s)
    | `Assoc fields ->
        `Assoc
          (List.map
             (fun (key, value) ->
               let key' = redact_text key in
               if masks_key key
               then (key', `String "[REDACTED]")
               else (key', redact value))
             fields)
    | `List items -> `List (List.map redact items)
    | (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _) as json -> json
  in
  redact json

let redact_json_with ~on_string json =
  redact_json_by ~masks_key:is_sensitive_key ~on_string json

let redact_json_strings json = redact_json_with ~on_string:redact_text json
