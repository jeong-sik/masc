open Masc_tui_core
open Json_decode_fields
open Wire_common

let ( let* ) = Result.bind

let board_list_path ?(sort_by = "recent") ?hearth ?(signal_only = true) ?limit
    ?offset () =
  let params =
    [ "sort_by=" ^ percent_encode sort_by ]
    @ (match hearth with
      | None -> []
      | Some h -> [ "hearth=" ^ percent_encode h ])
    @ (if signal_only then [ "signal_only=true"; "exclude_system=true" ] else [])
    @ (match limit with
      | None -> []
      | Some n -> [ Printf.sprintf "limit=%d" (max 1 n) ])
    @
    match offset with
    | None -> []
    | Some o -> [ Printf.sprintf "offset=%d" (max 0 o) ]
  in
  "/api/v1/board?" ^ String.concat "&" params

let board_post_path ~post_id ?comment_offset ?comment_limit () =
  let params =
    [ "format=flat" ]
    @ (match comment_offset with
      | None -> []
      | Some o -> [ Printf.sprintf "comment_offset=%d" (max 0 o) ])
    @
    match comment_limit with
    | None -> []
    | Some l -> [ Printf.sprintf "comment_limit=%d" (max 1 l) ]
  in
  Printf.sprintf "/api/v1/board/%s?%s" (percent_encode post_id)
    (String.concat "&" params)

let board_hearths_path = Board_hearths_graphql_query.get_path
let board_comment_path = "/api/v1/tools/masc_board_comment"
let board_vote_path = "/api/v1/tools/masc_board_vote"
let board_comment_vote_path = "/api/v1/tools/masc_board_comment_vote"
let board_pin_path = "/api/v1/dashboard/board/pin"
let board_delete_path = "/api/v1/dashboard/board/delete"

let wiki_index_path = Wiki_index_graphql_query.get_path

let wiki_page_path ~page = Wiki_page_graphql_query.get_path ~slug:page

(* The write goes to the REST route; only the read is GraphQL. *)
let wiki_put_path ~page = "/api/v1/wiki/" ^ percent_encode page

let wiki_log_path ~limit =
  Wiki_log_graphql_query.get_path ~limit:(max 1 limit)

let wiki_search_path ~query ~limit =
  Wiki_search_graphql_query.get_path ~limit:(max 1 limit) ~query

let wiki_lint_path = Wiki_lint_graphql_query.get_path
let published_artifacts_path = "/api/v1/published-artifacts"

let published_artifact_detail_path ~id ?revision () =
  let base = "/api/v1/published-artifacts/" ^ percent_encode id in
  match revision with
  | Some r when r > 0 -> Printf.sprintf "%s?revision=%d" base r
  | Some _ | None -> base

let published_artifact_checks_path = "/api/v1/published-artifact-checks"
let published_artifact_checks_read_path =
  Published_artifact_checks_graphql_query.get_path
let published_artifact_shares_path = "/api/v1/published-artifact-shares"

let world_memory_path = "/api/v1/memory/world"
let workspace_memory_inventory_path = "/api/v1/dashboard/workspace-memory-inventory"

let keeper_memory_os_internals_path ~keeper =
  Printf.sprintf "/api/v1/keepers/%s/memory-os-internals" (percent_encode keeper)

let keeper_memory_facts_path ~keeper =
  Printf.sprintf "/api/v1/keepers/%s/memory-facts" (percent_encode keeper)

let keeper_memory_activity_path ~keeper ?(limit = 50) () =
  Printf.sprintf "/api/v1/keepers/%s/memory-journal?activity=1&limit=%d"
    (percent_encode keeper) (max 1 limit)

let keeper_memory_health_path ?keeper () =
  match keeper with
  | None -> "/api/v1/dashboard/keeper-memory-health"
  | Some k ->
      "/api/v1/dashboard/keeper-memory-health?keeper=" ^ percent_encode k

let memory_diff_path ~keeper ?window ?from_rev ?to_rev () =
  let params =
    (match keeper with
    | None -> [ "scope=world" ]
    | Some k -> [ "scope=keeper"; "keeper=" ^ percent_encode k ])
    @ (match window with
      | None -> []
      | Some w -> [ "window=" ^ percent_encode w ])
    @ (match from_rev with
      | None -> []
      | Some r -> [ Printf.sprintf "from_rev=%d" r ])
    @
    match to_rev with
    | None -> []
    | Some r -> [ Printf.sprintf "to_rev=%d" r ]
  in
  "/api/v1/memory/diff?" ^ String.concat "&" params

let keeper_memory_act_path ~keeper =
  Printf.sprintf "/api/v1/keepers/%s/memory/act" (percent_encode keeper)

type post_kind =
  | Human_post
  | Automation_post
  | System_post

type post_visibility =
  | Vis_public
  | Vis_unlisted
  | Vis_internal
  | Vis_direct

type board_media_kind =
  | Media_audio
  | Media_midi

type board_typed_media = {
  media_kind : board_media_kind;
  label : string;
  bytes : int option;
}

type board_post = {
  id : string;
  title : string;
  body : string;
  author : string;
  hearth : string option;
  post_kind : post_kind option;
  visibility : post_visibility option;
  created_at_unix : float;
  updated_at_unix : float option;
  score : int;
  comment_count : int;
  author_karma : int Observed.t;
  succession_chain_root_id : string option;
  chain_depth : int option;
  is_signal : bool;
  pinned : bool;
  attachments : Wire_attachment.t list;
  typed_media : board_typed_media list;
}

type board_comment = {
  id : string;
  post_id : string;
  parent_id : string option;
  author : string;
  body : string;
  created_at_unix : float;
  score : int;
  attachments : Wire_attachment.t list;
}

type board_feed = {
  posts : board_post list;
  count : int;
  sort_by : string;
  signal_only : bool;
}

let post_kind_of_string raw =
  match raw with
  | "direct" | "human" | "human_post" -> Some Human_post
  | "automation" | "automation_post" -> Some Automation_post
  | "system" | "system_post" -> Some System_post
  | _ -> (
      match String.lowercase_ascii (String.trim raw) with
      | "direct" | "human" | "human_post" -> Some Human_post
      | "automation" | "automation_post" -> Some Automation_post
      | "system" | "system_post" -> Some System_post
      | _ -> None)

let post_visibility_of_string raw =
  match raw with
  | "public" -> Some Vis_public
  | "unlisted" -> Some Vis_unlisted
  | "internal" -> Some Vis_internal
  | "direct" -> Some Vis_direct
  | _ -> (
      match String.lowercase_ascii (String.trim raw) with
      | "public" -> Some Vis_public
      | "unlisted" -> Some Vis_unlisted
      | "internal" -> Some Vis_internal
      | "direct" -> Some Vis_direct
      | _ -> None)

let[@inline] is_trim_ws = function
  | ' ' | '\t' | '\n' | '\r' | '\012' -> true
  | _ -> false

let[@inline] starts_at_ci_lower raw offset prefix =
  let plen = String.length prefix in
  offset + plen <= String.length raw
  &&
  let rec loop k =
    k >= plen
    || (let c = Char.code (String.unsafe_get raw (offset + k)) in
        let lc = if c >= 65 && c <= 90 then c + 32 else c in
        lc = Char.code (String.unsafe_get prefix k) && loop (k + 1))
  in
  loop 0

let[@inline] equal_trimmed_ci_lower raw target =
  let len = String.length raw in
  let rec skip_l i =
    if i < len && is_trim_ws (String.unsafe_get raw i) then skip_l (i + 1) else i
  in
  let rec skip_r i start =
    if i > start && is_trim_ws (String.unsafe_get raw (i - 1)) then skip_r (i - 1) start
    else i
  in
  let start = skip_l 0 in
  let stop = skip_r len start in
  stop - start = String.length target && starts_at_ci_lower raw start target

let has_noise_prefix (raw : string) =
  let len = String.length raw in
  let rec skip_l i =
    if i < len && is_trim_ws (String.unsafe_get raw i) then skip_l (i + 1) else i
  in
  let i = skip_l 0 in
  if i >= len then false
  else
    match String.unsafe_get raw i with
    | 'v' | 'V' -> starts_at_ci_lower raw i "verify:"
    | '[' -> starts_at_ci_lower raw i "[verify]"
    | 'a' | 'A' -> starts_at_ci_lower raw i "approved task"
    | 'r' | 'R' -> starts_at_ci_lower raw i "rejected task"
    | _ -> false

let is_signal_board_post ~post_kind ~hearth ~title ~body =
  let is_system =
    match post_kind with
    | Some System_post -> true
    | Some (Human_post | Automation_post) | None -> false
  in
  let is_verification_hearth =
    match hearth with
    | Some h -> equal_trimmed_ci_lower h "verification"
    | None -> false
  in
  (not is_system)
  && (not is_verification_hearth)
  && (not (has_noise_prefix title))
  && not (has_noise_prefix body)

exception Board_decode_err of string

let[@inline] fail_board = function
  | Ok v -> v
  | Error msg -> raise (Board_decode_err msg)

let[@inline] board_trim_fast s =
  let len = String.length s in
  if len = 0 then ""
  else if
    (not (is_trim_ws (String.unsafe_get s 0)))
    && not (is_trim_ws (String.unsafe_get s (len - 1)))
  then s
  else String.trim s

let[@inline] board_req_str key = function
  | Some (`String s) -> s
  | None | Some `Null -> fail_board (missing_field key)
  | Some bad -> fail_board (field_type_error key "a string" bad)

let[@inline] board_req_nonblank key opt =
  let raw = board_req_str key opt in
  let trimmed = board_trim_fast raw in
  if String.equal trimmed "" then
    raise (Board_decode_err (Printf.sprintf "field %S must not be blank" key))
  else trimmed

let[@inline] board_opt_nonblank key = function
  | None | Some `Null -> None
  | Some (`String s) ->
      let trimmed = board_trim_fast s in
      if String.equal trimmed "" then None else Some trimmed
  | Some bad -> fail_board (field_type_error key "a string or null" bad)

let[@inline] board_req_int key = function
  | Some (`Int i) -> i
  | Some (`Intlit raw) -> (
      match int_of_string_opt raw with
      | Some i -> i
      | None ->
          raise
            (Board_decode_err (Printf.sprintf "field '%s' has invalid int %S" key raw)))
  | None | Some `Null -> fail_board (missing_field key)
  | Some bad -> fail_board (field_type_error key "an int" bad)

let[@inline] board_int_or key ~default = function
  | None | Some `Null -> default
  | Some _ as opt -> board_req_int key opt

let[@inline] board_opt_int key json = function
  | None | Some `Null -> None
  | Some (`Int i) -> Some i
  | Some _ -> fail_board (optional_int_field json key)

let[@inline] board_req_ts key = function
  | Some (`Float f) when Float.is_finite f -> f
  | Some (`Int i) -> Float.of_int i
  | Some (`String s) -> fail_board (parse_rfc3339_unix s)
  | None -> fail_board (missing_field key)
  | Some bad ->
      fail_board (field_type_error key "a unix timestamp or RFC3339 string" bad)

let[@inline] board_opt_ts key = function
  | None | Some `Null -> None
  | Some (`Float f) when Float.is_finite f -> Some f
  | Some (`Int i) -> Some (Float.of_int i)
  | Some (`String s) ->
      let trimmed = board_trim_fast s in
      if String.equal trimmed "" then None
      else Some (fail_board (parse_rfc3339_unix s))
  | Some bad ->
      fail_board
        (field_type_error key "a unix timestamp, RFC3339 string, or null" bad)

let decode_attachments_list = function
  | `List items ->
      List.filter_map
        (fun item ->
          match Wire_attachment.decode_attachment_ref item with
          | Ok att -> Some att
          | Error _ -> None)
        items
  | _ -> []

let decode_optional_attachments json =
  decode_attachments_list (member "attachments" json)

(* [masc_board_post]'s typed [attachments] argument is stored under
   [meta.attachments] as [{kind, url | artifact, name?}], not as an
   [AttachmentRef], so it has its own record. *)
let decode_typed_media_entry = function
  | `Assoc fields ->
      let text key =
        match List.assoc_opt key fields with
        | Some (`String s) when not (String.equal (String.trim s) "") -> Some s
        | _ -> None
      in
      let media_kind =
        match text "kind" with
        | Some "audio" -> Some Media_audio
        | Some "midi" -> Some Media_midi
        | _ -> None
      in
      let stored =
        match List.assoc_opt "artifact" fields with
        | Some (`Assoc [ ("_blob", (`Assoc _ as blob)) ]) -> (
            match member "sha256" blob, member "bytes" blob with
            | `String sha256, `Int bytes -> Some (sha256, bytes)
            | _ -> None)
        | _ -> None
      in
      let source =
        match text "url", stored with
        | Some url, None -> Some (url, None)
        | None, Some (sha256, bytes) ->
            let short = String.sub sha256 0 (Int.min 12 (String.length sha256)) in
            Some ("sha256:" ^ short, Some bytes)
        | Some _, Some _ | None, None -> None
      in
      (match media_kind, source with
       | Some media_kind, Some (fallback, bytes) ->
           let label = Option.value (text "name") ~default:fallback in
           Some { media_kind; label; bytes }
       | _ -> None)
  | _ -> None

let decode_typed_media = function
  | Some (`Assoc meta) -> (
      match List.assoc_opt "attachments" meta with
      | Some (`List entries) -> List.filter_map decode_typed_media_entry entries
      | _ -> [])
  | _ -> []

let decode_board_post ~observed_at json =
  match json with
  | `Assoc fields -> (
      let f_id = ref None in
      let f_title = ref None in
      let f_body = ref None in
      let f_content = ref None in
      let f_author = ref None in
      let f_hearth = ref None in
      let f_post_kind = ref None in
      let f_visibility = ref None in
      let f_created_at_unix = ref None in
      let f_created_at = ref None in
      let f_updated_at = ref None in
      let f_votes = ref None in
      let f_score = ref None in
      let f_comment_count = ref None in
      let f_author_karma = ref None in
      let f_chain_root = ref None in
      let f_chain_depth = ref None in
      let f_is_signal = ref None in
      let f_pinned = ref None in
      let f_attachments = ref None in
      let f_meta = ref None in
      let[@inline] set_once r v =
        if Option.is_none !r then r := Some v
      in
      List.iter
        (fun (k, v) ->
          match k with
          | "id" -> set_once f_id v
          | "title" -> set_once f_title v
          | "body" -> set_once f_body v
          | "content" -> set_once f_content v
          | "author" -> set_once f_author v
          | "hearth" -> set_once f_hearth v
          | "post_kind" -> set_once f_post_kind v
          | "visibility" -> set_once f_visibility v
          | "created_at_unix" -> set_once f_created_at_unix v
          | "created_at" -> set_once f_created_at v
          | "updated_at" -> set_once f_updated_at v
          | "votes" -> set_once f_votes v
          | "score" -> set_once f_score v
          | "comment_count" -> set_once f_comment_count v
          | "author_karma" -> set_once f_author_karma v
          | "succession_chain_root_id" -> set_once f_chain_root v
          | "chain_depth" -> set_once f_chain_depth v
          | "is_signal" -> set_once f_is_signal v
          | "pinned" -> set_once f_pinned v
          | "attachments" -> set_once f_attachments v
          | "meta" -> set_once f_meta v
          | _ -> ())
        fields;
      try
        let id = board_req_nonblank "id" !f_id in
        let title = board_req_str "title" !f_title in
        let body =
          match !f_body with
          | Some _ -> board_req_str "body" !f_body
          | None -> board_req_str "content" !f_content
        in
        let author = board_req_nonblank "author" !f_author in
        let hearth = board_opt_nonblank "hearth" !f_hearth in
        let post_kind =
          match board_opt_nonblank "post_kind" !f_post_kind with
          | None -> None
          | Some word -> (
              match post_kind_of_string word with
              | Some v -> Some v
              | None ->
                  raise
                    (Board_decode_err
                       (Printf.sprintf "unknown post_kind value %S" word)))
        in
        let visibility =
          match board_opt_nonblank "visibility" !f_visibility with
          | None -> None
          | Some word -> (
              match post_visibility_of_string word with
              | Some v -> Some v
              | None ->
                  raise
                    (Board_decode_err
                       (Printf.sprintf "unknown visibility value %S" word)))
        in
        let created_at_unix =
          match !f_created_at_unix with
          | Some _ -> board_req_ts "created_at_unix" !f_created_at_unix
          | None -> board_req_ts "created_at" !f_created_at
        in
        let updated_at_unix = board_opt_ts "updated_at" !f_updated_at in
        let score =
          match !f_votes with
          | Some _ -> board_req_int "votes" !f_votes
          | None -> board_int_or "score" ~default:0 !f_score
        in
        let comment_count =
          board_int_or "comment_count" ~default:0 !f_comment_count
        in
        let author_karma =
          match !f_author_karma with
          | None -> Observed.unreported
          | Some `Null -> Observed.absent
          | Some (`Int i) -> Observed.known ~observed_at i
          | Some bad -> fail_board (field_type_error "author_karma" "an integer" bad)
        in
        let succession_chain_root_id =
          board_opt_nonblank "succession_chain_root_id" !f_chain_root
        in
        let chain_depth = board_opt_int "chain_depth" json !f_chain_depth in
        let is_signal =
          match !f_is_signal with
          | Some (`Bool b) -> b
          | Some _ -> fail_board (required_bool_field json "is_signal")
          | None -> is_signal_board_post ~post_kind ~hearth ~title ~body
        in
        let pinned =
          match !f_pinned with
          | None | Some `Null -> false
          | Some (`Bool b) -> b
          | Some _ ->
              fail_board (decode_bool_field_or json "pinned" ~default:false)
        in
        let attachments =
          match !f_attachments with
          | Some v -> decode_attachments_list v
          | None -> []
        in
        Ok
          {
            id;
            title;
            body;
            author;
            hearth;
            post_kind;
            visibility;
            created_at_unix;
            updated_at_unix;
            score;
            comment_count;
            author_karma;
            succession_chain_root_id;
            chain_depth;
            is_signal;
            pinned;
            attachments;
            typed_media = decode_typed_media !f_meta;
          }
      with Board_decode_err msg -> Error msg)
  | _ ->
      let* id = required_nonblank_string json "id" in
      let* title = required_string_field json "title" in
      let* body =
        if has_field json "body" then required_string_field json "body"
        else required_string_field json "content"
      in
      let* author = required_nonblank_string json "author" in
      let* hearth = optional_nonblank_string json "hearth" in
      let* post_kind =
        decode_optional_enum ~field:"post_kind" post_kind_of_string json
      in
      let* visibility =
        decode_optional_enum ~field:"visibility" post_visibility_of_string json
      in
      let* created_at_unix =
        if has_field json "created_at_unix" then
          decode_timestamp_unix json "created_at_unix"
        else decode_timestamp_unix json "created_at"
      in
      let* updated_at_unix = decode_optional_timestamp_unix json "updated_at" in
      let* score =
        if has_field json "votes" then required_int_field json "votes"
        else int_field_or json "score" ~default:0
      in
      let* comment_count = int_field_or json "comment_count" ~default:0 in
      let* author_karma = observed_int ~observed_at json "author_karma" in
      let* succession_chain_root_id =
        optional_nonblank_string json "succession_chain_root_id"
      in
      let* chain_depth = optional_int_field json "chain_depth" in
      let* is_signal =
        if has_field json "is_signal" then required_bool_field json "is_signal"
        else Ok (is_signal_board_post ~post_kind ~hearth ~title ~body)
      in
      let* pinned = decode_bool_field_or json "pinned" ~default:false in
      let attachments = decode_optional_attachments json in
      Ok
        {
          id;
          title;
          body;
          author;
          hearth;
          post_kind;
          visibility;
          created_at_unix;
          updated_at_unix;
          score;
          comment_count;
          author_karma;
          succession_chain_root_id;
          chain_depth;
          is_signal;
          pinned;
          attachments;
          typed_media = decode_typed_media (Some (member "meta" json));
        }

let decode_board_comment json =
  let* id = required_nonblank_string json "id" in
  let* post_id = required_nonblank_string json "post_id" in
  let* parent_id = optional_nonblank_string json "parent_id" in
  let* author = required_nonblank_string json "author" in
  let* body =
    if has_field json "body" then required_string_field json "body"
    else required_string_field json "content"
  in
  let* created_at_unix =
    if has_field json "created_at_unix" then
      decode_timestamp_unix json "created_at_unix"
    else decode_timestamp_unix json "created_at"
  in
  (* A live thread comment carries its vote tallies (votes_up/votes_down);
     allow an explicit score field only when present in synthetic fixtures. *)
  let* score =
    if has_field json "score" then required_int_field json "score"
    else
      let* votes_up = required_nonnegative_int_field json "votes_up" in
      let* votes_down = required_nonnegative_int_field json "votes_down" in
      Ok (votes_up - votes_down)
  in
  let attachments = decode_optional_attachments json in
  Ok { id; post_id; parent_id; author; body; created_at_unix; score; attachments }

let decode_board_feed ~observed_at json =
  let* _, body = unwrap_v2_or_raw json in
  let* items = required_list_field body "posts" in
  let* posts = decode_list "posts" (decode_board_post ~observed_at) items in
  let* count = int_field_or body "count" ~default:(List.length posts) in
  let* sort_by =
    match optional_nonblank_string body "sort_by" with
    | Ok (Some s) -> Ok s
    | Ok None -> Ok "recent"
    | Error _ as err -> err
  in
  let* signal_only = decode_bool_field_or body "signal_only" ~default:false in
  Ok { posts; count; sort_by; signal_only }

let decode_board_thread ~observed_at json =
  let* _, body = unwrap_v2_or_raw json in
  let* post_json =
    if has_field body "post" then required_object_field body "post"
    else Ok body
  in
  let* post = decode_board_post ~observed_at post_json in
  let* comment_items = optional_list_field body "comments" in
  let* comments = decode_list "comments" decode_board_comment comment_items in
  Ok (post, comments)

type board_post_extras = {
  audience_label : string option;
  closed_by : string option;
  closed_successor_id : string option;
  flair_label : string option;
  reaction_summary : string option;
}

type board_feed_meta = {
  has_more : bool;
  filtered_out_count : int;
  signal_scan_truncated : bool;
  post_extras : (string * board_post_extras) list;
}

type board_comment_page = {
  offset : int;
  returned : int;
  total : int;
  next_offset : int option;
}

type board_thread_meta = {
  post_id : string;
  post_extras : board_post_extras option;
  comment_page : board_comment_page option;
  comment_audiences : (string * string) list;
}

let decode_audience_label_opt json =
  match member "audience" json with
  | `Assoc _ as aud -> (
      match optional_nonblank_string aud "kind" with
      | Ok (Some "targets") -> (
          match optional_string_list aud "targets" with
          | Ok (_ :: _ as ts) ->
              Some (String.concat ", " (List.map (fun s -> "@" ^ s) ts))
          | Ok [] | Error _ -> None)
      | Ok (Some "broadcast") -> Some "@all"
      | Ok (Some "thread_participants") -> Some "@thread"
      | Ok (Some _ | None) | Error _ -> None)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None

let decode_post_extras_opt json =
  let audience_label = decode_audience_label_opt json in
  let closed_by, closed_successor_id =
    match member "closed" json with
    | `Assoc _ as cl ->
        let by =
          match optional_nonblank_string cl "closed_by" with
          | Ok v -> v
          | Error _ -> None
        in
        let succ =
          match optional_nonblank_string cl "successor_id" with
          | Ok v -> v
          | Error _ -> None
        in
        (by, succ)
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
        (None, None)
  in
  let safe_reaction_token emoji =
    match String.trim emoji with
    | "👍" -> "+1"
    | "👎" -> "-1"
    | "❤️" | "❤" -> "<3"
    | "🔥" -> "fire"
    | "🚀" -> "ship"
    | "👀" -> "eyes"
    | "🎉" -> "tada"
    | "😄" -> ":)"
    | "🤔" -> "?"
    | s ->
        let is_ascii =
          String.length s > 0
          && String.for_all (fun c -> Char.code c >= 33 && Char.code c <= 126) s
        in
        if is_ascii then s else "rx"
  in
  let flair_label =
    match member "flair" json with
    | `Assoc _ as fl -> (
        let label =
          match optional_nonblank_string fl "label" with
          | Ok (Some l) -> Some l
          | Ok None | Error _ -> (
              match optional_nonblank_string fl "name" with
              | Ok v -> v
              | Error _ -> None)
        in
        match label with
        | Some l -> Some l
        | None -> (
            match optional_nonblank_string fl "emoji" with
            | Ok (Some e) -> Some (safe_reaction_token e)
            | Ok None | Error _ -> None))
    | `String s when not (String.equal (String.trim s) "") -> Some (String.trim s)
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
        None
  in
  let reaction_summary =
    match member "reactions" json with
    | `List items -> (
        let chips =
          List.filter_map
            (fun item ->
              match item with
              | `Assoc _ -> (
                  match
                    ( optional_nonblank_string item "emoji"
                    , optional_int_field item "count" )
                  with
                  | Ok (Some e), Ok (Some c) when c > 0 ->
                      Some (Printf.sprintf "%s:%d" (safe_reaction_token e) c)
                  | Ok (Some _ | None), Ok (Some _ | None)
                  | Error _, _
                  | _, Error _ ->
                      None)
              | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _
              | `List _ ->
                  None)
            items
        in
        match chips with [] -> None | _ :: _ -> Some (String.concat " " chips))
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ ->
        None
  in
  if
    Option.is_none audience_label
    && Option.is_none closed_by
    && Option.is_none closed_successor_id
    && Option.is_none flair_label
    && Option.is_none reaction_summary
  then None
  else
    Some
      {
        audience_label;
        closed_by;
        closed_successor_id;
        flair_label;
        reaction_summary;
      }

let decode_board_feed_meta json =
  let* _, body = unwrap_v2_or_raw json in
  let* has_more = decode_bool_field_or body "has_more" ~default:false in
  let* filtered_out_count = int_field_or body "filtered_out_count" ~default:0 in
  let* signal_scan_truncated =
    decode_bool_field_or body "signal_scan_truncated" ~default:false
  in
  let* items = optional_list_field body "posts" in
  let post_extras =
    List.filter_map
      (fun item ->
        match optional_nonblank_string item "id" with
        | Ok (Some id) ->
            Option.map (fun ex -> (id, ex)) (decode_post_extras_opt item)
        | Ok None | Error _ -> None)
      items
  in
  Ok { has_more; filtered_out_count; signal_scan_truncated; post_extras }

let decode_board_thread_meta json =
  let* _, body = unwrap_v2_or_raw json in
  let post_json =
    match member "post" body with
    | `Assoc _ as p -> p
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
        body
  in
  let* post_id = required_nonblank_string post_json "id" in
  let post_extras = decode_post_extras_opt post_json in
  let comment_page =
    match member "comment_page" body with
    | `Assoc _ as cp -> (
        let opt_int field =
          match optional_int_field cp field with Ok v -> v | Error _ -> None
        in
        match (opt_int "offset", opt_int "returned", opt_int "total") with
        | Some offset, Some returned, Some total ->
            let next_offset = opt_int "next_offset" in
            Some { offset; returned; total; next_offset }
        | None, _, _ | _, None, _ | _, _, None -> None)
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
        None
  in
  let* comment_items = optional_list_field body "comments" in
  let comment_audiences =
    List.filter_map
      (fun c ->
        match optional_nonblank_string c "id" with
        | Ok (Some cid) ->
            Option.map (fun a -> (cid, a)) (decode_audience_label_opt c)
        | Ok None | Error _ -> None)
      comment_items
  in
  Ok { post_id; post_extras; comment_page; comment_audiences }

type wiki_source =
  | Source_direct_experience
  | Source_research
  | Source_experiment
  | Source_observation

type wiki_frontmatter = {
  title : string;
  summary : string;
  source : wiki_source;
  author : string;
  created : string;
  updated : string;
  revision : int;
  tags : string list;
}

type wiki_unsupported_link =
  | Unsupported_anchor
  | Unsupported_scheme
  | Unsupported_path
  | Unsupported_not_markdown
  | Unsupported_wikilink

type wiki_link_target =
  | Link_page of { slug : string; exists : bool }
  | Link_own_file of string
  | Link_external of string
  | Link_invalid_name of string
  | Link_unsupported of wiki_unsupported_link

type wiki_outgoing_link = {
  text : string;
  target : wiki_link_target;
  raw : string;
  line : int;
}

type wiki_media =
  | Media_ready of { path : string }
  | Media_missing
  | Media_unavailable

type wiki_embed_target =
  | Embed_media of { sha256 : string; media : wiki_media }
  | Embed_wiki of { slug : string; exists : bool }
  | Embed_artifact of { id : string; exists : bool option }
  | Embed_invalid
  | Embed_unsupported

type wiki_embed_syntax =
  | Embed_obsidian
  | Embed_markdown_media

type wiki_embed = {
  target : wiki_embed_target;
  label : string option;
  syntax : wiki_embed_syntax;
  raw : string;
}

type wiki_lint_kind =
  | Broken_link
  | Unsupported_link
  | Broken_media_embed
  | Broken_wiki_embed
  | Broken_artifact_embed
  | Invalid_embed
  | Unsupported_embed
  | Orphan_page
  | Orphan_unconfirmed
  | Missing_sources
  | Hearsay_only
  | Unreadable_page
  | Revision_log_gap
  | Revision_log_hole
  | Other_lint of string

type wiki_lint_finding = {
  kind : wiki_lint_kind;
  subject : string;
  page : string option;
  file : string option;
  line : int option;
  target : string option;
  form : string option;
  reason : string option;
  log_revision : int option;
  page_revision : int option;
  missing_revision : int option;
}

type wiki_duplicate_candidate = {
  page_a : string;
  title_a : string;
  page_b : string;
  title_b : string;
  reason : string;
}

type wiki_unreadable_page = {
  file : string;
  reason : string;
}

type wiki_page_summary = {
  slug : string;
  file : string;
  title : string;
  summary : string;
  source : wiki_source;
  author : string;
  created : string;
  updated : string;
  revision : int;
  tags : string list;
  backlink_count : int;
  outgoing_link_count : int;
  sources_count : int;
  hearsay_count : int;
  sha256 : string;
}

type wiki_lint_counts = {
  broken_link : int;
  unsupported_link : int;
  broken_media_embed : int;
  broken_wiki_embed : int;
  broken_artifact_embed : int;
  invalid_embed : int;
  unsupported_embed : int;
  orphan : int;
  orphan_unconfirmed : int;
  missing_sources : int;
  hearsay_only : int;
  unreadable_page : int;
  revision_log_gap : int;
  revision_log_hole : int;
  duplicate_title_candidates : int;
}

type wiki_lint_tally = {
  duplicates : int;
  orphans : int;
  broken : int;
  other : int;
}

(* A kind this build does not know has no count field, since the decoder
   drops its key, so its findings are counted from the list. *)
let has_no_count = function
  | Broken_link | Unsupported_link | Broken_media_embed | Broken_wiki_embed
  | Broken_artifact_embed | Invalid_embed | Unsupported_embed | Orphan_page
  | Orphan_unconfirmed | Missing_sources | Hearsay_only | Unreadable_page
  | Revision_log_gap | Revision_log_hole ->
      false
  | Other_lint _ -> true

(* Warning 9 is on here: a count added to the record and left out of this
   pattern stops the build until it goes in one of the four. *)
let[@warning "+9"] wiki_lint_tally
    {
      broken_link;
      unsupported_link;
      broken_media_embed;
      broken_wiki_embed;
      broken_artifact_embed;
      invalid_embed;
      unsupported_embed;
      orphan;
      orphan_unconfirmed;
      missing_sources;
      hearsay_only;
      unreadable_page;
      revision_log_gap;
      revision_log_hole;
      duplicate_title_candidates;
    } ~findings =
  let uncounted =
    List.length
      (List.filter
         (fun (finding : wiki_lint_finding) -> has_no_count finding.kind)
         findings)
  in
  {
    duplicates = duplicate_title_candidates;
    orphans = orphan;
    broken =
      broken_link + broken_media_embed + broken_wiki_embed
      + broken_artifact_embed + unreadable_page;
    other =
      unsupported_link + invalid_embed + unsupported_embed + orphan_unconfirmed
      + missing_sources + hearsay_only + revision_log_gap + revision_log_hole
      + uncounted;
  }

type wiki_index_lint = {
  total_findings : int;
  counts : wiki_lint_counts;
  log_hole_suppressed : bool;
  orphans : string list;
  duplicate_title_candidates : wiki_duplicate_candidate list;
  findings : wiki_lint_finding list;
}

type wiki_index = {
  pages_total : int;
  pages_readable : int;
  pages_unreadable : int;
  pages : wiki_page_summary list;
  unreadable_pages : wiki_unreadable_page list;
  lint : wiki_index_lint;
}

type wiki_page_detail = {
  page : string;
  slug : string;
  file : string;
  frontmatter : wiki_frontmatter;
  sha256 : string;
  body_markdown : string;
  outgoing_links : wiki_outgoing_link list;
  embeds : wiki_embed list;
  backlinks : string list;
  lint_findings : wiki_lint_finding list;
}

type wiki_log_entry = {
  idx : int;
  written_at_unix : float;
  action : string;
  revision : int;
  page : string;
  author : string option;
  note : string option;
}

type wiki_log_response = {
  total_lines : int;
  entries : wiki_log_entry list;
  unknown_action : int;
  unreadable_line : int;
  limit : int;
}

type wiki_search_snippet = {
  line : int;
  text : string;
}

type wiki_search_tier =
  | Tier_whole_query
  | Tier_every_term

type wiki_search_result = {
  slug : string;
  title : string;
  summary : string;
  source : wiki_source;
  updated : string;
  revision : int;
  tags : string list;
  score : float;
  match_tier : wiki_search_tier;
  snippets : wiki_search_snippet list;
}

type wiki_search_response = {
  query : string;
  limit : int;
  results : wiki_search_result list;
}

type wiki_lint_report = {
  pages_total : int;
  pages_unreadable : int;
  findings : wiki_lint_finding list;
  counts : wiki_lint_counts;
  duplicate_title_candidates : wiki_duplicate_candidate list;
  log_hole_suppressed : bool;
  log_unknown_action : int;
  log_unreadable_line : int;
}

type wiki_put_request = {
  expected_revision : int option;
  expected_sha256 : string option;
  title : string;
  summary : string;
  source : wiki_source;
  tags : string list;
  body : string;
  note : string;
}

let wiki_source_to_string = function
  | Source_direct_experience -> "direct_experience"
  | Source_research -> "research"
  | Source_experiment -> "experiment"
  | Source_observation -> "observation"

let optional_nonnegative_count_field json key =
  match optional_int_field json key with
  | Ok (Some n) when n < 0 -> Error (Printf.sprintf "field %S must be >= 0, got %d" key n)
  | (Ok _ | Error _) as result -> result

let optional_nonnegative_count json key =
  Result.map (Option.value ~default:0) (optional_nonnegative_count_field json key)

let decode_wiki_log_entry (row : Wiki_log_graphql_t.entry) =
  let nonblank field value =
    if String.equal (String.trim value) "" then
      Error (Printf.sprintf "wikiLog.entries[].%s must not be blank" field)
    else Ok value
  in
  let nonnegative field value =
    if value < 0 then
      Error (Printf.sprintf "wikiLog.entries[].%s must not be negative" field)
    else Ok value
  in
  let* idx = nonnegative "idx" row.idx in
  let* written_at_unix =
    if Float.is_finite row.written_at then Ok row.written_at
    else Error "wikiLog.entries[].writtenAt must be finite"
  in
  let* action = nonblank "action" row.action in
  let* revision = nonnegative "revision" row.revision in
  let* page = nonblank "page" row.page in
  let present = function
    | Some v when not (String.equal (String.trim v) "") -> Some v
    | Some _ | None -> None
  in
  Ok
    {
      idx;
      written_at_unix;
      action;
      revision;
      page;
      author = present row.author;
      note = present row.note;
    }

let decode_wiki_log json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Wiki_log_graphql_t.query_root) =
    try
      Ok (Wiki_log_graphql_j.query_root_of_string (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("wikiLog GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg -> Error ("wikiLog GraphQL JSON error: " ^ msg)
  in
  let log = root.Wiki_log_graphql_t.wiki_log in
  let count field value =
    if value < 0 then
      Error (Printf.sprintf "wikiLog.%s must not be negative" field)
    else Ok value
  in
  let* total_lines = count "totalLines" log.total_lines in
  let* unknown_action = count "unknownAction" log.unknown_action in
  let* unreadable_line = count "unreadableLine" log.unreadable_line in
  let* limit = count "limit" log.limit in
  let* entries = decode_list "wikiLog.entries" decode_wiki_log_entry log.entries in
  Ok { total_lines; entries; unknown_action; unreadable_line; limit }

let decode_wiki_search_hit (row : Wiki_search_graphql_t.hit) =
  let nonblank field value =
    let trimmed = String.trim value in
    if String.equal trimmed "" then
      Error (Printf.sprintf "wikiSearch.results[].%s must not be blank" field)
    else Ok trimmed
  in
  let* slug = nonblank "slug" row.slug in
  let* title = nonblank "title" row.title in
  let source =
    match row.source with
    | Wiki_search_graphql_t.Source_direct_experience -> Source_direct_experience
    | Wiki_search_graphql_t.Source_research -> Source_research
    | Wiki_search_graphql_t.Source_experiment -> Source_experiment
    | Wiki_search_graphql_t.Source_observation -> Source_observation
  in
  let* updated = nonblank "updated" row.updated in
  let* revision =
    if row.revision < 0 then
      Error "wikiSearch.results[].revision must not be negative"
    else Ok row.revision
  in
  let* score =
    if Float.is_finite row.score then Ok row.score
    else Error "wikiSearch.results[].score must be finite"
  in
  let match_tier =
    match row.match_tier with
    | Wiki_search_graphql_t.Tier_whole_query -> Tier_whole_query
    | Wiki_search_graphql_t.Tier_every_term -> Tier_every_term
  in
  let* snippets =
    decode_list "snippets"
      (fun (s : Wiki_search_graphql_t.snippet) ->
        if s.line < 0 then
          Error "wikiSearch.results[].snippets[].line must not be negative"
        else Ok { line = s.line; text = s.text })
      row.snippets
  in
  Ok
    {
      slug;
      title;
      summary = row.summary;
      source;
      updated;
      revision;
      tags = row.tags;
      score;
      match_tier;
      snippets;
    }

let decode_wiki_search json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Wiki_search_graphql_t.query_root) =
    try
      Ok
        (Wiki_search_graphql_j.query_root_of_string
           (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("wikiSearch GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg -> Error ("wikiSearch GraphQL JSON error: " ^ msg)
  in
  let search = root.Wiki_search_graphql_t.wiki_search in
  let* query =
    match String.trim search.query with
    | "" -> Error "wikiSearch.query must not be blank"
    | trimmed -> Ok trimmed
  in
  let* limit =
    if search.limit < 0 then Error "wikiSearch.limit must not be negative"
    else Ok search.limit
  in
  let* results =
    decode_list "results" decode_wiki_search_hit search.results
  in
  Ok { query; limit; results }

let wiki_lint_kind_of_graphql = function
  | Wiki_lint_graphql_t.Kind_broken_link -> Broken_link
  | Wiki_lint_graphql_t.Kind_unsupported_link -> Unsupported_link
  | Wiki_lint_graphql_t.Kind_broken_media_embed -> Broken_media_embed
  | Wiki_lint_graphql_t.Kind_broken_wiki_embed -> Broken_wiki_embed
  | Wiki_lint_graphql_t.Kind_broken_artifact_embed -> Broken_artifact_embed
  | Wiki_lint_graphql_t.Kind_invalid_embed -> Invalid_embed
  | Wiki_lint_graphql_t.Kind_unsupported_embed -> Unsupported_embed
  | Wiki_lint_graphql_t.Kind_orphan -> Orphan_page
  | Wiki_lint_graphql_t.Kind_orphan_unconfirmed -> Orphan_unconfirmed
  | Wiki_lint_graphql_t.Kind_missing_sources -> Missing_sources
  | Wiki_lint_graphql_t.Kind_hearsay_only -> Hearsay_only
  | Wiki_lint_graphql_t.Kind_unreadable_page -> Unreadable_page
  | Wiki_lint_graphql_t.Kind_revision_log_gap -> Revision_log_gap
  | Wiki_lint_graphql_t.Kind_revision_log_hole -> Revision_log_hole

let zero_wiki_lint_counts =
  {
    broken_link = 0;
    unsupported_link = 0;
    broken_media_embed = 0;
    broken_wiki_embed = 0;
    broken_artifact_embed = 0;
    invalid_embed = 0;
    unsupported_embed = 0;
    orphan = 0;
    orphan_unconfirmed = 0;
    missing_sources = 0;
    hearsay_only = 0;
    unreadable_page = 0;
    revision_log_gap = 0;
    revision_log_hole = 0;
    duplicate_title_candidates = 0;
  }

let set_wiki_lint_count (counts : wiki_lint_counts)
    (kind : Wiki_lint_graphql_t.wiki_lint_kind) n =
  match kind with
  | Wiki_lint_graphql_t.Kind_broken_link -> { counts with broken_link = n }
  | Wiki_lint_graphql_t.Kind_unsupported_link ->
      { counts with unsupported_link = n }
  | Wiki_lint_graphql_t.Kind_broken_media_embed ->
      { counts with broken_media_embed = n }
  | Wiki_lint_graphql_t.Kind_broken_wiki_embed ->
      { counts with broken_wiki_embed = n }
  | Wiki_lint_graphql_t.Kind_broken_artifact_embed ->
      { counts with broken_artifact_embed = n }
  | Wiki_lint_graphql_t.Kind_invalid_embed -> { counts with invalid_embed = n }
  | Wiki_lint_graphql_t.Kind_unsupported_embed ->
      { counts with unsupported_embed = n }
  | Wiki_lint_graphql_t.Kind_orphan -> { counts with orphan = n }
  | Wiki_lint_graphql_t.Kind_orphan_unconfirmed ->
      { counts with orphan_unconfirmed = n }
  | Wiki_lint_graphql_t.Kind_missing_sources ->
      { counts with missing_sources = n }
  | Wiki_lint_graphql_t.Kind_hearsay_only -> { counts with hearsay_only = n }
  | Wiki_lint_graphql_t.Kind_unreadable_page ->
      { counts with unreadable_page = n }
  | Wiki_lint_graphql_t.Kind_revision_log_gap ->
      { counts with revision_log_gap = n }
  | Wiki_lint_graphql_t.Kind_revision_log_hole ->
      { counts with revision_log_hole = n }

(* The server lists every kind once, zero included; a kind the list leaves out
   counts 0. A repeated kind is two answers for one number, so it is refused
   rather than summed. *)
let decode_wiki_lint_count_list ~what ~duplicates
    (rows : Wiki_lint_graphql_t.count list) =
  let step acc (row : Wiki_lint_graphql_t.count) =
    let* counts, seen = acc in
    if row.count < 0 then Error (what ^ ".counts[].count must not be negative")
    else if List.mem row.kind seen then
      Error (what ^ ".counts must list each kind once")
    else Ok (set_wiki_lint_count counts row.kind row.count, row.kind :: seen)
  in
  let* counts, _ =
    List.fold_left step
      (Ok ({ zero_wiki_lint_counts with duplicate_title_candidates = duplicates }, []))
      rows
  in
  Ok counts

let decode_wiki_lint_finding_row ~what (row : Wiki_lint_graphql_t.finding) =
  let blank_is_absent = function
    | None -> None
    | Some text ->
        let trimmed = String.trim text in
        if String.equal trimmed "" then None else Some trimmed
  in
  let* subject =
    match String.trim row.subject with
    | "" -> Error (what ^ ".findings[].subject must not be blank")
    | trimmed -> Ok trimmed
  in
  Ok
    {
      kind = wiki_lint_kind_of_graphql row.kind;
      subject;
      page = blank_is_absent row.page;
      file = blank_is_absent row.file;
      line = row.line;
      target = blank_is_absent row.target;
      form = blank_is_absent row.form;
      reason = blank_is_absent row.reason;
      log_revision = row.log_revision;
      page_revision = row.page_revision;
      missing_revision = row.missing_revision;
    }

let decode_wiki_lint_duplicate_row ~what (row : Wiki_lint_graphql_t.duplicate) =
  let nonblank field value =
    match String.trim value with
    | "" ->
        Error
          (Printf.sprintf
             "%s.duplicateTitleCandidates[].%s must not be blank" what field)
    | trimmed -> Ok trimmed
  in
  let* page_a = nonblank "pageA" row.page_a in
  let* page_b = nonblank "pageB" row.page_b in
  let* reason = nonblank "reason" row.reason in
  Ok { page_a; title_a = row.title_a; page_b; title_b = row.title_b; reason }

let decode_wiki_lint json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Wiki_lint_graphql_t.query_root) =
    try
      Ok
        (Wiki_lint_graphql_j.query_root_of_string (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("wikiLint GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg -> Error ("wikiLint GraphQL JSON error: " ^ msg)
  in
  let lint = root.Wiki_lint_graphql_t.wiki_lint in
  let nonnegative what n =
    if n < 0 then Error (Printf.sprintf "wikiLint.%s must not be negative" what)
    else Ok n
  in
  let* pages_total = nonnegative "pagesTotal" lint.pages_total in
  let* pages_unreadable = nonnegative "pagesUnreadable" lint.pages_unreadable in
  let* log_unknown_action =
    nonnegative "logUnknownAction" lint.log_unknown_action
  in
  let* log_unreadable_line =
    nonnegative "logUnreadableLine" lint.log_unreadable_line
  in
  let* duplicate_title_candidates =
    decode_list "duplicateTitleCandidates"
      (decode_wiki_lint_duplicate_row ~what:"wikiLint")
      lint.duplicate_title_candidates
  in
  let* counts =
    decode_wiki_lint_count_list ~what:"wikiLint"
      ~duplicates:(List.length duplicate_title_candidates)
      lint.counts
  in
  let* findings =
    decode_list "findings"
      (decode_wiki_lint_finding_row ~what:"wikiLint")
      lint.findings
  in
  Ok
    {
      pages_total;
      pages_unreadable;
      findings;
      counts;
      duplicate_title_candidates;
      log_hole_suppressed = lint.log_hole_suppressed;
      log_unknown_action;
      log_unreadable_line;
    }

let lint_kind_of_index_kind = function
  | Wiki_index_graphql_t.Kind_broken_link -> Wiki_lint_graphql_t.Kind_broken_link
  | Wiki_index_graphql_t.Kind_unsupported_link ->
      Wiki_lint_graphql_t.Kind_unsupported_link
  | Wiki_index_graphql_t.Kind_broken_media_embed ->
      Wiki_lint_graphql_t.Kind_broken_media_embed
  | Wiki_index_graphql_t.Kind_broken_wiki_embed ->
      Wiki_lint_graphql_t.Kind_broken_wiki_embed
  | Wiki_index_graphql_t.Kind_broken_artifact_embed ->
      Wiki_lint_graphql_t.Kind_broken_artifact_embed
  | Wiki_index_graphql_t.Kind_invalid_embed ->
      Wiki_lint_graphql_t.Kind_invalid_embed
  | Wiki_index_graphql_t.Kind_unsupported_embed ->
      Wiki_lint_graphql_t.Kind_unsupported_embed
  | Wiki_index_graphql_t.Kind_orphan -> Wiki_lint_graphql_t.Kind_orphan
  | Wiki_index_graphql_t.Kind_orphan_unconfirmed ->
      Wiki_lint_graphql_t.Kind_orphan_unconfirmed
  | Wiki_index_graphql_t.Kind_missing_sources ->
      Wiki_lint_graphql_t.Kind_missing_sources
  | Wiki_index_graphql_t.Kind_hearsay_only ->
      Wiki_lint_graphql_t.Kind_hearsay_only
  | Wiki_index_graphql_t.Kind_unreadable_page ->
      Wiki_lint_graphql_t.Kind_unreadable_page
  | Wiki_index_graphql_t.Kind_revision_log_gap ->
      Wiki_lint_graphql_t.Kind_revision_log_gap
  | Wiki_index_graphql_t.Kind_revision_log_hole ->
      Wiki_lint_graphql_t.Kind_revision_log_hole

(* The index read declares its own copy of the lint types (the generator reads
   one ATD file per read), so its rows go through the lint decoders above. *)
let decode_wiki_index_count_list ~duplicates
    (rows : Wiki_index_graphql_t.count list) =
  decode_wiki_lint_count_list ~what:"wikiIndex.lint" ~duplicates
    (List.map
       (fun (r : Wiki_index_graphql_t.count) ->
         {
           Wiki_lint_graphql_t.kind = lint_kind_of_index_kind r.kind;
           count = r.count;
         })
       rows)

let decode_wiki_index_finding_row (r : Wiki_index_graphql_t.finding) =
  decode_wiki_lint_finding_row ~what:"wikiIndex.lint"
    {
      Wiki_lint_graphql_t.kind = lint_kind_of_index_kind r.kind;
      subject = r.subject;
      page = r.page;
      file = r.file;
      line = r.line;
      target = r.target;
      form = r.form;
      reason = r.reason;
      log_revision = r.log_revision;
      page_revision = r.page_revision;
      missing_revision = r.missing_revision;
    }

let decode_wiki_index_duplicate_row (r : Wiki_index_graphql_t.duplicate) =
  decode_wiki_lint_duplicate_row ~what:"wikiIndex.lint"
    {
      Wiki_lint_graphql_t.page_a = r.page_a;
      title_a = r.title_a;
      page_b = r.page_b;
      title_b = r.title_b;
      reason = r.reason;
    }

let decode_wiki_index_page (row : Wiki_index_graphql_t.page) =
  let nonblank field value =
    match String.trim value with
    | "" ->
        Error (Printf.sprintf "wikiIndex.pages[].%s must not be blank" field)
    | trimmed -> Ok trimmed
  in
  let nonnegative field n =
    if n < 0 then
      Error (Printf.sprintf "wikiIndex.pages[].%s must not be negative" field)
    else Ok n
  in
  let* slug = nonblank "slug" row.slug in
  let* file = nonblank "file" row.file in
  let* title = nonblank "title" row.title in
  let source =
    match row.source with
    | Wiki_index_graphql_t.Source_direct_experience -> Source_direct_experience
    | Wiki_index_graphql_t.Source_research -> Source_research
    | Wiki_index_graphql_t.Source_experiment -> Source_experiment
    | Wiki_index_graphql_t.Source_observation -> Source_observation
  in
  let* author = nonblank "author" row.author in
  let* created = nonblank "created" row.created in
  let* updated = nonblank "updated" row.updated in
  let* revision = nonnegative "revision" row.revision in
  let* backlink_count = nonnegative "backlinkCount" row.backlink_count in
  let* outgoing_link_count =
    nonnegative "outgoingLinkCount" row.outgoing_link_count
  in
  let* sources_count = nonnegative "sourcesCount" row.sources_count in
  let* hearsay_count = nonnegative "hearsayCount" row.hearsay_count in
  let* sha256 = nonblank "sha256" row.sha256 in
  Ok
    {
      slug;
      file;
      title;
      summary = row.summary;
      source;
      author;
      created;
      updated;
      revision;
      tags = row.tags;
      backlink_count;
      outgoing_link_count;
      sources_count;
      hearsay_count;
      sha256;
    }

let decode_wiki_index_unreadable_row (row : Wiki_index_graphql_t.unreadable_page)
    =
  match String.trim row.file with
  | "" -> Error "wikiIndex.unreadablePages[].file must not be blank"
  | file -> Ok { file; reason = row.reason }

let decode_wiki_index json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Wiki_index_graphql_t.query_root) =
    try
      Ok
        (Wiki_index_graphql_j.query_root_of_string (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("wikiIndex GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg -> Error ("wikiIndex GraphQL JSON error: " ^ msg)
  in
  let index = root.Wiki_index_graphql_t.wiki_index in
  let nonnegative what n =
    if n < 0 then Error (Printf.sprintf "wikiIndex.%s must not be negative" what)
    else Ok n
  in
  let* pages_total = nonnegative "pagesTotal" index.pages_total in
  let* pages_readable = nonnegative "pagesReadable" index.pages_readable in
  let* pages_unreadable = nonnegative "pagesUnreadable" index.pages_unreadable in
  let* pages = decode_list "pages" decode_wiki_index_page index.pages in
  let* unreadable_pages =
    decode_list "unreadablePages" decode_wiki_index_unreadable_row
      index.unreadable_pages
  in
  let lint = index.lint in
  let* total_findings = nonnegative "lint.totalFindings" lint.total_findings in
  let* duplicate_title_candidates =
    decode_list "duplicateTitleCandidates" decode_wiki_index_duplicate_row
      lint.duplicate_title_candidates
  in
  let* counts =
    decode_wiki_index_count_list
      ~duplicates:(List.length duplicate_title_candidates)
      lint.counts
  in
  let* findings =
    decode_list "findings" decode_wiki_index_finding_row lint.findings
  in
  Ok
    {
      pages_total;
      pages_readable;
      pages_unreadable;
      pages;
      unreadable_pages;
      lint =
        {
          total_findings;
          counts;
          log_hole_suppressed = lint.log_hole_suppressed;
          orphans = lint.orphans;
          duplicate_title_candidates;
          findings;
        };
    }

(* The page read declares its own copy of the source and lint types (the
   generator reads one ATD file per read), so its findings go through the lint
   decoders above. *)
let lint_kind_of_page_kind = function
  | Wiki_page_graphql_t.Kind_broken_link -> Wiki_lint_graphql_t.Kind_broken_link
  | Wiki_page_graphql_t.Kind_unsupported_link ->
      Wiki_lint_graphql_t.Kind_unsupported_link
  | Wiki_page_graphql_t.Kind_broken_media_embed ->
      Wiki_lint_graphql_t.Kind_broken_media_embed
  | Wiki_page_graphql_t.Kind_broken_wiki_embed ->
      Wiki_lint_graphql_t.Kind_broken_wiki_embed
  | Wiki_page_graphql_t.Kind_broken_artifact_embed ->
      Wiki_lint_graphql_t.Kind_broken_artifact_embed
  | Wiki_page_graphql_t.Kind_invalid_embed ->
      Wiki_lint_graphql_t.Kind_invalid_embed
  | Wiki_page_graphql_t.Kind_unsupported_embed ->
      Wiki_lint_graphql_t.Kind_unsupported_embed
  | Wiki_page_graphql_t.Kind_orphan -> Wiki_lint_graphql_t.Kind_orphan
  | Wiki_page_graphql_t.Kind_orphan_unconfirmed ->
      Wiki_lint_graphql_t.Kind_orphan_unconfirmed
  | Wiki_page_graphql_t.Kind_missing_sources ->
      Wiki_lint_graphql_t.Kind_missing_sources
  | Wiki_page_graphql_t.Kind_hearsay_only ->
      Wiki_lint_graphql_t.Kind_hearsay_only
  | Wiki_page_graphql_t.Kind_unreadable_page ->
      Wiki_lint_graphql_t.Kind_unreadable_page
  | Wiki_page_graphql_t.Kind_revision_log_gap ->
      Wiki_lint_graphql_t.Kind_revision_log_gap
  | Wiki_page_graphql_t.Kind_revision_log_hole ->
      Wiki_lint_graphql_t.Kind_revision_log_hole

let decode_wiki_page_finding_row (r : Wiki_page_graphql_t.finding) =
  decode_wiki_lint_finding_row ~what:"wikiPage"
    {
      Wiki_lint_graphql_t.kind = lint_kind_of_page_kind r.kind;
      subject = r.subject;
      page = r.page;
      file = r.file;
      line = r.line;
      target = r.target;
      form = r.form;
      reason = r.reason;
      log_revision = r.log_revision;
      page_revision = r.page_revision;
      missing_revision = r.missing_revision;
    }

let wiki_page_nonblank field value =
  match String.trim value with
  | "" -> Error (Printf.sprintf "wikiPage.%s must not be blank" field)
  | trimmed -> Ok trimmed

let wiki_page_nonnegative field n =
  if n < 0 then Error (Printf.sprintf "wikiPage.%s must not be negative" field)
  else Ok n

(* The [shape] spellings are the first step's [Wiki_link.Unsupported] names. *)
let wiki_unsupported_link_of_shape = function
  | "anchor" -> Ok Unsupported_anchor
  | "scheme" -> Ok Unsupported_scheme
  | "path" -> Ok Unsupported_path
  | "not_markdown" -> Ok Unsupported_not_markdown
  | "wikilink" -> Ok Unsupported_wikilink
  | other -> Error (Printf.sprintf "unknown wiki link shape %S" other)

let decode_wiki_page_link (row : Wiki_page_graphql_t.outgoing_link) =
  let target_text () = wiki_page_nonblank "outgoingLinks[].target" row.target in
  let* target =
    match row.kind with
    | Wiki_page_graphql_t.Link_page ->
        let* slug = target_text () in
        (match row.exists with
         | Some exists -> Ok (Link_page { slug; exists })
         | None -> Error "wikiPage.outgoingLinks[].exists is required for a page link")
    | Wiki_page_graphql_t.Link_own_file ->
        let* file = target_text () in
        Ok (Link_own_file file)
    | Wiki_page_graphql_t.Link_external ->
        let* url = target_text () in
        Ok (Link_external url)
    | Wiki_page_graphql_t.Link_invalid_name ->
        let* raw = target_text () in
        Ok (Link_invalid_name raw)
    | Wiki_page_graphql_t.Link_unsupported ->
        (match row.shape with
         | Some shape ->
             let* unsupported = wiki_unsupported_link_of_shape shape in
             Ok (Link_unsupported unsupported)
         | None ->
             Error "wikiPage.outgoingLinks[].shape is required for an unsupported link")
  in
  let* line = wiki_page_nonnegative "outgoingLinks[].line" row.line in
  Ok ({ text = row.text; target; raw = row.raw; line } : wiki_outgoing_link)

(* What the server could say about a media embed: whether the attachment is
   there, and where it is served. *)
let decode_wiki_media ~exists ~path ~sha256 =
  match exists, path with
  | Some true, Some path ->
      let matches_sha =
        match Wire_attachment.served_path path with
        | Some (Attachment_id id) -> String.equal id ("att_" ^ sha256)
        | Some (Media_token token) -> String.equal token sha256
        | None -> false
      in
      if matches_sha then Ok (Media_ready { path })
      else Error "wiki media path does not match its SHA-256 target"
  | Some false, None -> Ok Media_missing
  | (Some true | None), None -> Ok Media_unavailable
  | (Some false | None), Some _ -> Error "wiki media path requires exists=true"

let decode_wiki_page_embed (row : Wiki_page_graphql_t.embed) =
  let target_text () = wiki_page_nonblank "embeds[].target" row.target in
  let* target =
    match row.kind with
    | Wiki_page_graphql_t.Embed_media ->
        let* sha256 = target_text () in
        if not (Wire_runtime.is_lowercase_sha256_hex sha256) then
          Error "wiki media target must be a lowercase SHA-256 digest"
        else
          let* media = decode_wiki_media ~exists:row.exists ~path:row.path ~sha256 in
          Ok (Embed_media { sha256; media })
    | Wiki_page_graphql_t.Embed_wiki ->
        let* slug = target_text () in
        (match row.exists with
         | Some exists -> Ok (Embed_wiki { slug; exists })
         | None -> Error "wikiPage.embeds[].exists is required for a wiki embed")
    | Wiki_page_graphql_t.Embed_artifact ->
        let* id = target_text () in
        Ok (Embed_artifact { id; exists = row.exists })
    | Wiki_page_graphql_t.Embed_invalid -> Ok Embed_invalid
    | Wiki_page_graphql_t.Embed_unsupported -> Ok Embed_unsupported
  in
  let syntax =
    match row.syntax with
    | Wiki_page_graphql_t.Syntax_obsidian -> Embed_obsidian
    | Wiki_page_graphql_t.Syntax_markdown_media -> Embed_markdown_media
  in
  let* raw = wiki_page_nonblank "embeds[].raw" row.raw in
  Ok ({ target; label = row.label; syntax; raw } : wiki_embed)

let decode_wiki_page_detail json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Wiki_page_graphql_t.query_root) =
    try
      Ok (Wiki_page_graphql_j.query_root_of_string (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("wikiPage GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg -> Error ("wikiPage GraphQL JSON error: " ^ msg)
  in
  let page = root.Wiki_page_graphql_t.wiki_page in
  let* slug = wiki_page_nonblank "slug" page.slug in
  let* file = wiki_page_nonblank "file" page.file in
  let* title = wiki_page_nonblank "title" page.title in
  let source =
    match page.source with
    | Wiki_page_graphql_t.Source_direct_experience -> Source_direct_experience
    | Wiki_page_graphql_t.Source_research -> Source_research
    | Wiki_page_graphql_t.Source_experiment -> Source_experiment
    | Wiki_page_graphql_t.Source_observation -> Source_observation
  in
  let* author = wiki_page_nonblank "author" page.author in
  let* created = wiki_page_nonblank "created" page.created in
  let* updated = wiki_page_nonblank "updated" page.updated in
  let* revision = wiki_page_nonnegative "revision" page.revision in
  let* sha256 = wiki_page_nonblank "sha256" page.sha256 in
  let* outgoing_links =
    decode_list "outgoingLinks" decode_wiki_page_link page.outgoing_links
  in
  let* embeds = decode_list "embeds" decode_wiki_page_embed page.embeds in
  let* lint_findings =
    decode_list "lintFindings" decode_wiki_page_finding_row page.lint_findings
  in
  Ok
    {
      page = slug;
      slug;
      file;
      frontmatter =
        { title; summary = page.summary; source; author; created; updated;
          revision; tags = page.tags };
      sha256;
      body_markdown = page.body_markdown;
      outgoing_links;
      embeds;
      backlinks = page.backlinks;
      lint_findings;
    }

let encode_wiki_put_request req =
  let rev_field =
    match req.expected_revision with
    | None -> []
    | Some r -> [ ("expected_revision", `Int r) ]
  in
  let sha_field =
    match req.expected_sha256 with
    | None -> []
    | Some s -> [ ("expected_sha256", `String s) ]
  in
  `Assoc
    (rev_field @ sha_field
    @ [
        ("title", `String req.title);
        ("summary", `String req.summary);
        ("source", `String (wiki_source_to_string req.source));
        ("tags", `List (List.map (fun t -> `String t) req.tags));
        ("body", `String req.body);
        ("note", `String req.note);
      ])

type artifact_format = [ `Html | `Markdown ]

type artifact_body = {
  sha256 : string;
  bytes : int;
  mime : string;
}

type artifact_entry = {
  id : string;
  revision : int;
  title : string;
  summary : string;
  author : string;
  created_at_unix : float;
  body : artifact_body;
}

type artifact_revision_summary = {
  revision : int;
  title : string;
  summary : string;
  format : artifact_format;
  author : string;
  created_at_unix : float option;
  sha256 : string;
  bytes : int;
  mime_type : string;
  preview : string option;
  task_id : string option;
  goal_id : string option;
}

type artifact_sharing = { shared : bool; version : int }

type published_artifact_detail = {
  artifact : artifact_entry;
  content : string;
  revisions : artifact_revision_summary list;
  sharing : artifact_sharing option;
}

let artifact_format_of_mime mime_type =
  let lower_mime = String.lowercase_ascii (String.trim mime_type) in
  if
    String.starts_with ~prefix:"text/html" lower_mime
    || String.starts_with ~prefix:"application/xhtml" lower_mime
  then `Html
  else `Markdown

let artifact_format_of_entry (a : artifact_entry) =
  artifact_format_of_mime a.body.mime

let artifact_extension = function
  | `Html -> ".html"
  | `Markdown -> ".md"

let decode_artifact_format ~mime_type json =
  match optional_nonblank_string json "format" with
  | Error _ as err -> err
  | Ok (Some raw) -> (
      match String.lowercase_ascii (String.trim raw) with
      | "html" -> Ok `Html
      | "markdown" | "md" -> Ok `Markdown
      | other -> Error ("unknown artifact format: " ^ other))
  | Ok None -> Ok (artifact_format_of_mime mime_type)

let decode_optional_text_field json key =
  match member key json with
  | `Null -> Ok None
  | `String s -> Ok (Some s)
  | bad -> field_type_error key "a string or null" bad

let decode_artifact_created_at json =
  let* ts_primary = decode_optional_timestamp_unix json "created_at" in
  match ts_primary with
  | Some _ as hit -> Ok hit
  | None -> decode_optional_timestamp_unix json "created_at_unix"

(* A row is [Published_artifact.summary_to_json]: the latest revision of one
   artifact, its body a content-addressed [_blob] reference. *)
let decode_artifact_body json =
  let* blob = required_object_field json "_blob" in
  let* sha256 = required_nonblank_string blob "sha256" in
  let* bytes = required_nonnegative_int_field blob "bytes" in
  let* mime = required_nonblank_string blob "mime" in
  Ok ({ sha256; bytes; mime } : artifact_body)

let decode_artifact_entry json =
  let* id = required_nonblank_string json "id" in
  let* revision = required_int_field json "revision" in
  let* () =
    if revision >= 1 then Ok ()
    else Error (Printf.sprintf "field \"revision\" must be >= 1, got %d" revision)
  in
  let* title = required_nonblank_string json "title" in
  let* summary = required_nonblank_string json "summary" in
  let* author = required_nonblank_string json "author" in
  let* created_at_unix = decode_timestamp_unix json "created_at" in
  let* body_obj = required_object_field json "body" in
  let* body = decode_artifact_body body_obj in
  Ok
    ({ id; revision; title; summary; author; created_at_unix; body }
      : artifact_entry)

let decode_artifact_revision_summary json =
  let* revision = required_int_field json "revision" in
  let* title_opt = optional_nonblank_string json "title" in
  let title = Option.value ~default:"" title_opt in
  let* summary_opt = optional_string_field json "summary" in
  let summary = Option.value ~default:"" summary_opt in
  let* author_opt = optional_nonblank_string json "author" in
  let author = Option.value ~default:"" author_opt in
  let* created_at_unix = decode_artifact_created_at json in
  let* body_opt = optional_object_field json "body" in
  let* src =
    match body_opt with
    | None -> Ok json
    | Some body_obj ->
        let* blob_opt = optional_object_field body_obj "_blob" in
        Ok (Option.value ~default:body_obj blob_opt)
  in
  let* sha256 = required_nonblank_string src "sha256" in
  let* bytes = required_nonnegative_int_field src "bytes" in
  let* mime_opt = optional_nonblank_string src "mime" in
  let* mime_type =
    match mime_opt with
    | Some m -> Ok m
    | None -> (
        match optional_nonblank_string src "mime_type" with
        | Ok (Some m) -> Ok m
        | Ok None -> Ok "text/plain"
        | Error _ as err -> err)
  in
  let* preview = decode_optional_text_field src "preview" in
  let* format = decode_artifact_format ~mime_type json in
  let* task_id = optional_nonblank_string json "task_id" in
  let* goal_id = optional_nonblank_string json "goal_id" in
  Ok
    {
      revision;
      title;
      summary;
      format;
      author;
      created_at_unix;
      sha256;
      bytes;
      mime_type;
      preview;
      task_id;
      goal_id;
    }

let decode_artifacts_list json =
  let* _, body = unwrap_v2_or_raw json in
  let* items = required_list_field body "artifacts" in
  decode_list "artifacts" decode_artifact_entry items

let decode_published_artifact_detail json =
  let* _, body = unwrap_v2_or_raw json in
  let* artifact_json = required_object_field body "artifact" in
  let* artifact = decode_artifact_entry artifact_json in
  let* content = required_string_field body "content" in
  let* rev_items = optional_list_field body "revisions" in
  let* revisions =
    decode_list "revisions" decode_artifact_revision_summary rev_items
  in
  let* shared = optional_bool_field body "shared" in
  let* version = optional_int_field body "share_version" in
  let* sharing =
    match (shared, version) with
    | None, None -> Ok None
    | Some shared, Some version -> Ok (Some { shared; version })
    | None, Some _ | Some _, None ->
        Error "artifact sharing requires both shared and share_version"
  in
  Ok { artifact; content; revisions; sharing }

type board_hearth_entry = {
  name : string;
  count : int;
}

let decode_board_hearth_entry (row : Board_hearths_graphql_t.board_hearth) =
  let name = String.trim row.name in
  if String.equal name "" then Error "boardHearths[].name must not be blank"
  else if row.count < 0 then Error "boardHearths[].count must not be negative"
  else Ok { name; count = row.count }

let decode_board_hearths json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Board_hearths_graphql_t.query_root) =
    try
      Ok
        (Board_hearths_graphql_j.query_root_of_string
           (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("boardHearths GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("boardHearths GraphQL JSON error: " ^ msg)
  in
  decode_list "boardHearths" decode_board_hearth_entry
    root.Board_hearths_graphql_t.board_hearths

let encode_board_create ~title ~body ?hearth ?(attachment_ids = []) () =
  let base = [ ("title", `String title); ("body", `String body) ] in
  let hearth_field =
    match hearth with
    | Some h when not (String.equal (String.trim h) "") ->
        [ ("hearth", `String (String.trim h)) ]
    | Some _ | None -> []
  in
  let att_ids =
    List.filter_map
      (fun id ->
        let t = String.trim id in
        if String.equal t "" then None else Some (`String t))
      attachment_ids
  in
  let att_field =
    match att_ids with
    | [] -> []
    | xs -> [ ("attachment_ids", `List xs) ]
  in
  `Assoc (base @ hearth_field @ att_field)

let encode_board_comment ~post_id ~content ?parent_id () =
  let base =
    [ ("post_id", `String post_id); ("content", `String content) ]
  in
  let fields =
    match parent_id with
    | Some pid when not (String.equal (String.trim pid) "") ->
        base @ [ ("parent_id", `String (String.trim pid)) ]
    | Some _ | None -> base
  in
  `Assoc fields

let vote_dir_str = function `Up -> "up" | `Down -> "down"

let encode_board_vote ~post_id ~direction =
  `Assoc
    [ ("post_id", `String post_id); ("direction", `String (vote_dir_str direction)) ]

let encode_board_comment_vote ~comment_id ~direction =
  `Assoc
    [
      ("comment_id", `String comment_id);
      ("direction", `String (vote_dir_str direction));
    ]

let encode_board_pin ~post_id ~pinned =
  `Assoc [ ("post_id", `String (String.trim post_id)); ("pinned", `Bool pinned) ]

let encode_board_delete ~post_id =
  `Assoc [ ("post_id", `String (String.trim post_id)) ]

type artifact_check = {
  id : string;
  revision : int;
  body_sha256 : string;
  checked : bool;
  change_id : string;
  changed_by : string;
  changed_at : string;
}

type artifact_share_result = {
  id : string;
  shared : bool;
  version : int;
  outcome : [ `Applied | `Conflict ];
}

let decode_artifact_check_entry json =
  let* id = required_nonblank_string json "id" in
  let* revision = required_int_field json "revision" in
  let* body_sha256 = required_nonblank_string json "body_sha256" in
  let* checked = required_bool_field json "checked" in
  let* change_id = required_nonblank_string json "change_id" in
  let* changed_by = required_nonblank_string json "changed_by" in
  let* changed_at = required_nonblank_string json "changed_at" in
  Ok { id; revision; body_sha256; checked; change_id; changed_by; changed_at }

let decode_artifact_check_row (row : Published_artifact_checks_graphql_t.artifact_check) :
    (artifact_check, string) result =
  let require_nonblank field value =
    if String.equal (String.trim value) "" then
      Error (Printf.sprintf "publishedArtifactChecks.checks[].%s must not be blank" field)
    else Ok value
  in
  let* id = require_nonblank "id" row.id in
  let* body_sha256 = require_nonblank "bodySha256" row.body_sha256 in
  let* change_id = require_nonblank "changeId" row.change_id in
  let* changed_by = require_nonblank "changedBy" row.changed_by in
  let* changed_at = require_nonblank "changedAt" row.changed_at in
  let checked =
    match row.state with
    | Published_artifact_checks_graphql_t.CHECKED -> true
    | Published_artifact_checks_graphql_t.UNCHECKED -> false
  in
  Ok { id; revision = row.revision; body_sha256; checked; change_id; changed_by; changed_at }

let decode_artifact_checks json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Published_artifact_checks_graphql_t.query_root) =
    try
      Ok
        (Published_artifact_checks_graphql_j.query_root_of_string
           (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("artifact checks GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("artifact checks GraphQL JSON error: " ^ msg)
  in
  match root.Published_artifact_checks_graphql_t.published_artifact_checks with
  | ArtifactChecksUnavailable u -> Error ("artifact checks unavailable: " ^ u.detail)
  | ArtifactChecksListing l ->
      List.fold_left
        (fun acc row ->
          let* xs = acc in
          let* decoded = decode_artifact_check_row row in
          Ok (decoded :: xs))
        (Ok []) l.checks
      |> Result.map List.rev

let decode_artifact_check_reply json =
  let* _, body = unwrap_v2_or_raw json in
  let* check_obj = required_object_field body "check" in
  decode_artifact_check_entry check_obj

let encode_artifact_check_request ?expected_workspace ~id ~revision ~body_sha256
    ~checked ~expected_change_id () =
  let ws_fields =
    match expected_workspace with
    | Some (base_path, masc_root) ->
        [
          ( "expected_workspace",
            `Assoc
              [ ("base_path", `String base_path); ("masc_root", `String masc_root) ] );
        ]
    | None -> []
  in
  let exp_change =
    match expected_change_id with
    | Some cid -> `String cid
    | None -> `Null
  in
  `Assoc
    (ws_fields
    @ [
        ("id", `String id);
        ("revision", `Int revision);
        ("body_sha256", `String body_sha256);
        ("checked", `Bool checked);
        ("expected_change_id", exp_change);
      ])

let encode_artifact_share_request ~expected_workspace:(base_path, masc_root) ~id
    ~shared ~operation_id ~expected_version ~expected_artifact_revision
    ~expected_artifact_sha256 =
  `Assoc
    [
      ( "expected_workspace",
        `Assoc
          [ ("base_path", `String base_path); ("masc_root", `String masc_root) ] );
      ("id", `String id);
      ("shared", `Bool shared);
      ("operation_id", `String operation_id);
      ("expected_version", `Int expected_version);
      ("expected_artifact_revision", `Int expected_artifact_revision);
      ("expected_artifact_sha256", `String expected_artifact_sha256);
    ]

let decode_artifact_share_response json =
  let* _, body = unwrap_v2_or_raw json in
  let* id = required_nonblank_string body "id" in
  let* cur = required_object_field body "current" in
  let* shared = required_bool_field cur "shared" in
  let* version = required_nonnegative_int_field cur "version" in
  let* receipt = required_object_field body "receipt" in
  let* outcome_str = required_nonblank_string receipt "outcome" in
  let* outcome =
    match outcome_str with
    | "applied" -> Ok `Applied
    | "conflict" -> Ok `Conflict
    | other -> Error ("unknown artifact share outcome: " ^ other)
  in
  Ok { id; shared; version; outcome }

type world_ledger_state =
  | World_ledger_missing
  | World_ledger_available

type briefing_status =
  | Briefing_missing
  | Briefing_current
  | Briefing_stale
  | Briefing_unavailable

type writer_state =
  | Writer_open
  | Writer_idle
  | Writer_asking
  | Writer_resting
  | Writer_refused_at_bottom
  | Writer_booting
  | Writer_retired
  | Writer_stopped of string
  | Writer_no_writer

type memory_recovery_act =
  | Act_resume
  | Act_adopt of { observed : string }
  | Act_restart_reading of { observed : string }
  | Act_skip_item of { turn_log : string; line : int }
  | Act_skip_line of { offset : int }

type world_edge_kind =
  | World_edge_supersedes
  | World_edge_refines
  | World_edge_contradicts

let world_edge_kind_rank = function
  | World_edge_supersedes -> 0
  | World_edge_refines -> 1
  | World_edge_contradicts -> 2

let equal_world_edge_kind a b =
  Int.equal (world_edge_kind_rank a) (world_edge_kind_rank b)

let world_edge_kind_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "supersedes" -> Some World_edge_supersedes
  | "refines" -> Some World_edge_refines
  | "contradicts" -> Some World_edge_contradicts
  | _ -> None

type world_memory_edge = {
  from_fact_id : string;
  to_fact_id : string;
  kind : world_edge_kind;
  reason : string;
}

type world_claim = {
  claim_id : string;
  claim : string;
  stage : string;
  supporting_keepers : string list;
  support_count : int;
  has_source_bound : bool;
  category : string option;
  scope : string option;
}

type competing_claim = {
  store_kind : string;
  keeper_id : string;
  path : string option;
  claim_sha256 : string;
  resolved : bool;
  claim : string option;
  category : string option;
  origin : string option;
  first_seen_unix : float option;
  last_seen_unix : float option;
}

type memory_conflict = {
  conflict_id : string;
  description : string;
  member_count : int;
  competing_claims : competing_claim list;
}

type snapshot_file_status =
  | Snapshot_file_present of { sha : string; bytes : int }
  | Snapshot_file_fault of string

type librarian_writer_row = {
  keeper : string;
  state : writer_state;
  available_act_tokens : string list;
  snapshot_file : snapshot_file_status option;
}

type librarian_writers_section =
  | Writers_none_in_process
  | Writers_running of {
      error_count : int;
      warn_count : int;
      keepers : librarian_writer_row list;
    }

type world_briefing = {
  status : briefing_status;
  text : string option;
  source_ids_count : int;
  error : string option;
  building_pass : (int * int) option;
}

type world_memory = {
  ledger_state : world_ledger_state;
  ledger_sha256 : string option;
  claims_count : int;
  facts_count : int;
  conflicts_count : int;
  excluded_count : int;
  claims : world_claim list;
  edges : world_memory_edge list;
  active_conflicts : memory_conflict list;
  briefing : world_briefing;
  librarian_writers : librarian_writers_section;
  ordinary_absence_detail : string option;
}

type memory_scope =
  | Scope_world
  | Scope_keeper of string

type memory_diff_range = {
  window : string option;
  from_rev : int option;
  to_rev : int option;
  from_unix : float option;
  to_unix : float option;
}

type retrieval_heat_summary = {
  hot : int;
  warm : int;
  cold : int;
  never_retrieved : int;
  total_events : int;
  unreadable_event_lines : int;
}

type memory_heat =
  | Heat_hot
  | Heat_warm
  | Heat_cold
  | Heat_never_retrieved

type fact_retrieval = {
  retrieval_count : int;
  last_retrieved_at_unix : float option;
  heat : memory_heat;
}

type modification_relation =
  | Revision
  | Program_revision
  | Program_absorption

type memory_revision_tick = {
  rev : int;
  at_unix : float;
  source : string;
  added : int;
  removed : int;
  invalidated : int;
}

type memory_fact_entry = {
  event_order : int option;
  added_at_rev : int option;
  memory_id : string;
  category : string;
  origin : string;
  text : string;
  first_seen_unix : float;
  last_seen_unix : float option;
  retrieval : fact_retrieval option;
}

type successor_body_source = Same_commit | Held_before | Current_snapshot | Archived_fact

type memory_updated_fact = {
  event_order : int option;
  relation : modification_relation;
  at_rev : int option;
  at_unix : float option;
  before : memory_fact_entry;
  after : memory_fact_entry;
  after_source : successor_body_source option;
}

type memory_retracted_fact = {
  event_order : int option;
  memory_id : string;
  category : string;
  text : string;
  removed_at_rev : int option;
  at_unix : float option;
  removed_by : string option;
  drop_reason : string option;
}

type memory_invalidated_fact = {
  event_order : int option;
  memory_id : string;
  text : string;
  at_rev : int option;
  at_unix : float option;
  missing_premise_ids : string list;
}

type history_limit = Live_rows | Live_bytes | Archive_rows | Archive_bytes | Result_rows | Result_bytes

type folded_history =
  { through_seq : int; min_revision : int; max_revision : int; min_at : float; max_at : float }

type keeper_history_coverage =
  | Complete_history
  | Complete_with_retention of folded_history
  | Partial_history of
      { missing_sequences : (int * int) list
      ; unsequenced_in_window : int
      ; unplaced_in_revision_range : int
      ; folded_detail : folded_history option
      ; retention_applies : bool
      ; input_limited : bool
      ; output_limited : bool
      ; limit_causes : history_limit list
      ; conflicting_sequences : int
      ; unreadable_lines : int
      ; unresolved_successors : int
      ; snapshot_ahead : bool
      ; snapshot_behind : bool
      }

type keeper_diff_counts = {
  total_facts_now : int;
  added : int;
  updated : int;
  retracted : int;
  invalidated : int;
  journal_failures_in_window : int;
  journal_quarantines_in_window : int;
  undecodable_journal_lines : int;
  history_coverage : keeper_history_coverage option;
}

type keeper_writer_status =
  | Keeper_writer_none_in_process
  | Keeper_writer_none
  | Keeper_writer_active of {
      state : writer_state;
      available_act_tokens : string list;
      snapshot_file : snapshot_file_status option;
    }

type world_diff_counts = {
  total_claims_now : int;
  added : int;
  updated : int;
  retracted : int;
  incomplete_batches : int;
  aborted_batches : int;
}

type world_change_history = {
  edge_changes : int;
  index_updates : int;
  digest_commits : int;
  missing_evidence : int;
  retained_from_seq : int option;
}

type world_revision_op =
  | World_op_added
  | World_op_retracted
  | World_op_other of string

let classify_world_revision_op op =
  match String.lowercase_ascii (String.trim op) with
  | "added" -> World_op_added
  | "retracted" -> World_op_retracted
  | other -> World_op_other other

type world_revision_tick = {
  rev : int;
  batch_id : string;
  fact_id : string;
  recorded_at : string;
  op : string;
}

type world_change_entry = {
  claim_id : string option;
  author_keeper : string option;
  seq : int;
  batch_id : string;
  fact_id : string;
  summary : string;
  recorded_at : string;
  claim_text : string option;
  payload : Yojson.Safe.t;
}

type world_updated_entry = {
  claim_id : string option;
  author_keeper : string option;
  seq : int;
  fact_id : string;
  summary : string;
  recorded_at : string;
  before_text : string option;
  claim_text : string option;
  before : Yojson.Safe.t;
  after : Yojson.Safe.t;
}

type memory_diff_body =
  | Keeper_diff of {
      counts : keeper_diff_counts;
      revisions : memory_revision_tick list;
      added : memory_fact_entry list;
      updated : memory_updated_fact list;
      retracted : memory_retracted_fact list;
      invalidated : memory_invalidated_fact list;
      writer_status : keeper_writer_status option;
    }
  | World_diff of {
      counts : world_diff_counts;
      history : world_change_history option;
      unparseable_timestamps : int;
      revisions : world_revision_tick list;
      added : world_change_entry list;
      updated : world_updated_entry list;
      retracted : world_change_entry list;
    }

type memory_diff = {
  scope : memory_scope;
  range : memory_diff_range;
  retrieval_heat : retrieval_heat_summary option;
  body : memory_diff_body;
}

type memory_act_answer =
  | Memory_act_done of writer_state
  | Memory_act_refused of { code : string; detail : string option }
  | Memory_act_invalid of string
  | Memory_act_no_writer

let world_ledger_state_of_string = function
  | "missing" -> Some World_ledger_missing
  | "available" -> Some World_ledger_available
  | _ -> None

let briefing_status_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "missing" -> Some Briefing_missing
  | "current" -> Some Briefing_current
  | "stale" -> Some Briefing_stale
  | "unavailable" -> Some Briefing_unavailable
  | _ -> None

let decode_writer_state_string json field =
  let* raw = required_nonblank_string json field in
  match String.lowercase_ascii raw with
  | "open" -> Ok Writer_open
  | "idle" -> Ok Writer_idle
  | "asking" -> Ok Writer_asking
  | "resting" -> Ok Writer_resting
  | "refused_at_bottom" -> Ok Writer_refused_at_bottom
  | "booting" -> Ok Writer_booting
  | "retired" -> Ok Writer_retired
  | "no_writer" -> Ok Writer_no_writer
  | "stopped" ->
      let* reason =
        match optional_nonblank_string json "stop" with
        | Ok (Some r) -> Ok r
        | Ok None -> (
            match optional_nonblank_string json "stopped" with
            | Ok (Some r) -> Ok r
            | Ok None -> (
                match optional_nonblank_string json "stop_reason" with
                | Ok (Some r) -> Ok r
                | Ok None -> Ok "stopped"
                | Error _ as err -> err)
            | Error _ as err -> err)
        | Error _ as err -> err
      in
      Ok (Writer_stopped reason)
  | other -> Error (Printf.sprintf "unknown memory writer state %S" other)

let decode_world_claim json =
  let* claim_id = required_nonblank_string json "claim_id" in
  let* claim = required_string_field json "claim" in
  let* stage = required_nonblank_string json "stage" in
  let* supporting_keepers = required_string_list json "supporting_keepers" in
  let* support_count = required_nonnegative_int_field json "support_count" in
  let* has_source_bound = required_bool_field json "has_source_bound" in
  let* category = optional_nonblank_string json "category" in
  let* scope = optional_nonblank_string json "scope" in
  Ok
    {
      claim_id;
      claim;
      stage;
      supporting_keepers;
      support_count;
      has_source_bound;
      category;
      scope;
    }

let decode_world_memory_edge json =
  let* from_fact_id = required_nonblank_string json "from_fact_id" in
  let* to_fact_id = required_nonblank_string json "to_fact_id" in
  let* kind = decode_enum ~field:"kind" world_edge_kind_of_string json in
  let* reason = required_string_field json "reason" in
  Ok { from_fact_id; to_fact_id; kind; reason }

let decode_competing_claim json =
  let* store_kind = required_nonblank_string json "store_kind" in
  let* keeper_id = required_nonblank_string json "keeper_id" in
  let* path = optional_nonblank_string json "path" in
  let* claim_sha256 = required_nonblank_string json "claim_sha256" in
  let* resolved = required_bool_field json "resolved" in
  let* claim = optional_nonblank_string json "claim" in
  let* category = optional_nonblank_string json "category" in
  let* origin = optional_nonblank_string json "origin" in
  let* first_seen_unix = optional_finite_float json "first_seen_unix" in
  let* last_seen_unix = optional_finite_float json "last_seen_unix" in
  Ok
    {
      store_kind;
      keeper_id;
      path;
      claim_sha256;
      resolved;
      claim;
      category;
      origin;
      first_seen_unix;
      last_seen_unix;
    }

let decode_conflict json =
  let* conflict_id = required_nonblank_string json "conflict_id" in
  let* description = required_string_field json "description" in
  let* member_count = required_nonnegative_int_field json "member_count" in
  let* items = required_list_field json "competing_claims" in
  let* competing_claims =
    decode_list "competing_claims" decode_competing_claim items
  in
  Ok { conflict_id; description; member_count; competing_claims }

let decode_snapshot_file_opt json =
  match optional_object_field json "snapshot_file" with
  | Ok None -> Ok None
  | Error _ as err -> err
  | Ok (Some sf) -> (
      match optional_nonblank_string sf "sha", optional_int_field sf "bytes" with
      | Ok (Some sha), Ok (Some bytes) ->
          Ok (Some (Snapshot_file_present { sha; bytes = max 0 bytes }))
      | Ok (Some sha), Ok None ->
          Ok (Some (Snapshot_file_present { sha; bytes = 0 }))
      | Ok None, _ -> (
          match optional_nonblank_string sf "fault" with
          | Ok (Some f) -> Ok (Some (Snapshot_file_fault f))
          | Ok None -> Ok None
          | Error _ as err -> err)
      | Error _ as err, _ | _, (Error _ as err) -> err)

let decode_librarian_writer_entry json =
  let* keeper = required_nonblank_string json "keeper" in
  let* row_obj = required_object_field json "row" in
  let* state = decode_writer_state_string row_obj "state" in
  let* available_act_tokens = optional_string_list row_obj "available_acts" in
  let* snapshot_file = decode_snapshot_file_opt row_obj in
  Ok { keeper; state; available_act_tokens; snapshot_file }

let decode_librarian_writers_section json =
  let* writers_mode = required_nonblank_string json "writers" in
  match writers_mode with
  | "none_in_process" -> Ok Writers_none_in_process
  | "running" ->
      let* error_count = required_nonnegative_int_field json "error" in
      let* warn_count = required_nonnegative_int_field json "warn" in
      let* keeper_items = required_list_field json "keepers" in
      let* keepers =
        decode_list "keepers" decode_librarian_writer_entry keeper_items
      in
      Ok (Writers_running { error_count; warn_count; keepers })
  | other -> Error (Printf.sprintf "unknown librarian_writers state %S" other)

let decode_world_briefing json =
  let* status = decode_enum ~field:"status" briefing_status_of_string json in
  let* text = optional_nonblank_string json "text" in
  let* source_ids_count =
    required_nonnegative_int_field json "source_ids_count"
  in
  let* error = optional_nonblank_string json "error" in
  let* building_pass =
    match optional_object_field json "building_pass" with
    | Ok None -> Ok None
    | Ok (Some bp) ->
        let* target = required_nonnegative_int_field bp "target" in
        let* remaining = required_nonnegative_int_field bp "remaining" in
        Ok (Some (target, remaining))
    | Error _ as err -> err
  in
  Ok { status; text; source_ids_count; error; building_pass }

let decode_world_memory json =
  let* _, body = unwrap_v2_or_raw json in
  let* ledger_state =
    decode_enum ~field:"ledger_state" world_ledger_state_of_string body
  in
  let* inv_obj = required_object_field body "inventory" in
  let* ledger_sha256 = optional_nonblank_string inv_obj "ledger_sha256" in
  let* claims_count = required_nonnegative_int_field inv_obj "claims_count" in
  let* facts_count = required_nonnegative_int_field inv_obj "facts_count" in
  let* conflicts_count =
    required_nonnegative_int_field inv_obj "conflicts_count"
  in
  let* excluded_count =
    required_nonnegative_int_field inv_obj "excluded_count"
  in
  let* ordinary_absence_detail =
    match optional_object_field inv_obj "ordinary_absence" with
    | Ok (Some oa) -> optional_nonblank_string oa "detail"
    | Ok None -> Ok None
    | Error _ as err -> err
  in
  let* claim_items = required_list_field body "claims" in
  let* claims = decode_list "claims" decode_world_claim claim_items in
  let* edges =
    if has_field body "edges" then
      let* edge_items = required_list_field body "edges" in
      decode_list "edges" decode_world_memory_edge edge_items
    else Ok []
  in
  let* conflict_items = required_list_field body "active_conflicts" in
  let* active_conflicts =
    decode_list "active_conflicts" decode_conflict conflict_items
  in
  let* briefing_obj = required_object_field body "briefing" in
  let* briefing = decode_world_briefing briefing_obj in
  let* writers_obj = required_object_field body "librarian_writers" in
  let* librarian_writers = decode_librarian_writers_section writers_obj in
  Ok
    {
      ledger_state;
      ledger_sha256;
      claims_count;
      facts_count;
      conflicts_count;
      excluded_count;
      claims;
      edges;
      active_conflicts;
      briefing;
      librarian_writers;
      ordinary_absence_detail;
    }

let decode_workspace_memory_inventory_as_world_memory json =
  let* _, body = unwrap_v2_or_raw json in
  let* status_str = required_nonblank_string body "status" in
  let* ledger_state =
    match String.lowercase_ascii (String.trim status_str) with
    | "available" -> Ok World_ledger_available
    | "missing" -> Ok World_ledger_missing
    | other ->
        Error
          (Printf.sprintf "unknown workspace-memory-inventory status %S" other)
  in
  let* ledger_sha256 = optional_nonblank_string body "ledger_sha256" in
  let* claims_count = optional_nonnegative_count body "claim_count" in
  let* conflicts_count = optional_nonnegative_count body "conflict_count" in
  let* excluded_count = optional_nonnegative_count body "excluded_count" in
  let* oa_opt = optional_object_field body "ordinary_absence" in
  let* facts_count, ordinary_absence_detail =
    match oa_opt with
    | None -> Ok (0, None)
    | Some oa ->
        let* facts = optional_nonnegative_count oa "facts" in
        let* detail = optional_nonblank_string oa "detail" in
        let* status_oa = optional_nonblank_string oa "status" in
        let detail' =
          match detail with Some _ as d -> d | None -> status_oa
        in
        Ok (facts, detail')
  in
  let* briefing_opt = optional_object_field body "briefing" in
  let* briefing =
    match briefing_opt with
    | None ->
        Ok
          {
            status = Briefing_missing;
            text = None;
            source_ids_count = 0;
            error = None;
            building_pass = None;
          }
    | Some br ->
        let* raw_status = required_nonblank_string br "status" in
        let* status =
          match String.lowercase_ascii (String.trim raw_status) with
          | "current" -> Ok Briefing_current
          | "stale" -> Ok Briefing_stale
          | "missing" | "pending" -> Ok Briefing_missing
          | "unavailable" -> Ok Briefing_unavailable
          | other ->
              Error (Printf.sprintf "unknown inventory briefing status %S" other)
        in
        let* building_pass =
          match optional_object_field br "building" with
          | Ok None -> Ok None
          | Ok (Some bp) ->
              let* target = required_nonnegative_int_field bp "target" in
              let* remaining = required_nonnegative_int_field bp "remaining" in
              Ok (Some (target, remaining))
          | Error _ as err -> err
        in
        Ok
          {
            status;
            text = None;
            source_ids_count = claims_count;
            error = None;
            building_pass;
          }
  in
  Ok
    {
      ledger_state;
      ledger_sha256;
      claims_count;
      facts_count;
      conflicts_count;
      excluded_count;
      claims = [];
      edges = [];
      active_conflicts = [];
      briefing;
      librarian_writers = Writers_none_in_process;
      ordinary_absence_detail;
    }

let memory_heat_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "hot" -> Some Heat_hot
  | "warm" -> Some Heat_warm
  | "cold" -> Some Heat_cold
  | "never_retrieved" -> Some Heat_never_retrieved
  | _ -> None

let relation_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "revision" -> Some Revision
  | "program_revision" -> Some Program_revision
  | "program_absorption" -> Some Program_absorption
  | _ -> None

let decode_diff_range json =
  let* window = optional_nonblank_string json "window" in
  let* from_rev = optional_int_field json "from_rev" in
  let* to_rev = optional_int_field json "to_rev" in
  let* from_unix = optional_finite_float json "from_unix" in
  let* to_unix = optional_finite_float json "to_unix" in
  Ok { window; from_rev; to_rev; from_unix; to_unix }

let decode_complete_retrieval_heat json =
  let* hot = required_nonnegative_int_field json "hot" in
  let* warm = required_nonnegative_int_field json "warm" in
  let* cold = required_nonnegative_int_field json "cold" in
  let* never_retrieved =
    required_nonnegative_int_field json "never_retrieved"
  in
  let* total_events = required_nonnegative_int_field json "total_events" in
  let* unreadable_event_lines =
    required_nonnegative_int_field json "unreadable_event_lines"
  in
  Ok { hot; warm; cold; never_retrieved; total_events; unreadable_event_lines }

let decode_retrieval_heat json =
  let* status = required_nonblank_string json "status" in
  match status with
  | "complete" -> Result.map Option.some (decode_complete_retrieval_heat json)
  | "incomplete" -> Ok None
  | other -> Error (Printf.sprintf "unknown retrieval heat status %S" other)

let decode_revision_tick json =
  let* rev = required_nonnegative_int_field json "rev" in
  let* at_unix = required_finite_float json "at_unix" in
  let* source = required_nonblank_string json "source" in
  let* added = required_nonnegative_int_field json "added" in
  let* removed = required_nonnegative_int_field json "removed" in
  let* invalidated = required_nonnegative_int_field json "invalidated" in
  Ok { rev; at_unix; source; added; removed; invalidated }

let decode_fact_entry json =
  let* event_order = optional_int_field json "order" in
  let* added_at_rev = optional_int_field json "added_at_rev" in
  let* memory_id = required_nonblank_string json "memory_id" in
  let* category = required_nonblank_string json "category" in
  let* origin = required_nonblank_string json "origin" in
  let* text = required_string_field json "text" in
  let* first_seen_unix = required_finite_float json "first_seen_unix" in
  let* last_seen_unix = optional_finite_float json "last_seen_unix" in
  let* retrieval_count = required_nullable_int_field json "retrieval_count" in
  let* last_retrieved_at_unix =
    required_nullable_float_field json "last_retrieved_at_unix"
  in
  let* raw_heat = required_nullable_nonblank_string_field json "heat" in
  let* retrieval =
    match retrieval_count, last_retrieved_at_unix, raw_heat with
    | None, None, None -> Ok None
    | Some retrieval_count, last_retrieved_at_unix, Some raw_heat
      when retrieval_count >= 0 ->
        (match memory_heat_of_string raw_heat with
         | Some heat -> Ok (Some { retrieval_count; last_retrieved_at_unix; heat })
         | None -> Error (Printf.sprintf "unknown memory heat %S" raw_heat))
    | _ -> Error "inconsistent fact retrieval observation"
  in
  Ok
    {
      event_order;
      added_at_rev;
      memory_id;
      category;
      origin;
      text;
      first_seen_unix;
      last_seen_unix;
      retrieval;
    }

let event_coordinates json key =
  let* revision = optional_int_field json key in
  let* at = optional_finite_float json "at_unix" in
  match revision, at with
  | Some rev, _ when rev < 0 -> Error ("negative revision in " ^ key)
  | None, None -> Error ("missing revision and event time in " ^ key)
  | Some _, _ | None, Some _ -> Ok (revision, at)

let decode_updated_fact json =
  let* relation = decode_enum ~field:"relation" relation_of_string json in
  let* event_order = optional_int_field json "order" in
  let* at_rev, at_unix = event_coordinates json "at_rev" in
  let* before_obj = required_object_field json "before" in
  let* before = decode_fact_entry before_obj in
  let* after_obj = required_object_field json "after" in
  let* after = decode_fact_entry after_obj in
  let* source = optional_nonblank_string json "after_source" in
  let* after_source = match source with
    | None -> Ok None | Some "same_commit" -> Ok (Some Same_commit)
    | Some "held_before" -> Ok (Some Held_before) | Some "current_snapshot" -> Ok (Some Current_snapshot)
    | Some "archived_fact" -> Ok (Some Archived_fact) | Some other -> Error ("unknown successor source: " ^ other)
  in
  Ok { event_order; relation; at_rev; at_unix; before; after; after_source }

let decode_retracted_fact json =
  let* memory_id = required_nonblank_string json "memory_id" in
  let* category = required_nonblank_string json "category" in
  let* text = required_string_field json "text" in
  let* event_order = optional_int_field json "order" in
  let* removed_at_rev, at_unix = event_coordinates json "removed_at_rev" in
  let* removed_by = optional_nonblank_string json "removed_by" in
  let* drop_reason = optional_nonblank_string json "drop_reason" in
  Ok { event_order; memory_id; category; text; removed_at_rev; at_unix; removed_by; drop_reason }

let decode_invalidated_fact json =
  let* memory_id = required_nonblank_string json "memory_id" in
  let* text = required_string_field json "text" in
  let* event_order = optional_int_field json "order" in
  let* at_rev, at_unix = event_coordinates json "at_rev" in
  let* missing_premise_ids = required_string_list json "missing_premise_ids" in
  Ok { event_order; memory_id; text; at_rev; at_unix; missing_premise_ids }

let decode_keeper_history_coverage data =
  let* object_ = optional_object_field data "coverage" in
  match object_ with
  | None -> Ok None
  | Some obj ->
    let* state = required_nonblank_string obj "status" in
    let* folded = optional_object_field obj "folded_detail" in
    let* folded_detail = match folded with
      | None -> Ok None
      | Some f ->
        let* through_seq = required_nonnegative_int_field f "through_seq" in
        let* min_revision = required_nonnegative_int_field f "min_revision" in
        let* max_revision = required_nonnegative_int_field f "max_revision" in
        let* min_at = required_finite_float f "min_at" in
        let* max_at = required_finite_float f "max_at" in
        if through_seq < 1 || min_revision > max_revision || min_at > max_at then Error "invalid folded history range"
        else Ok (Some { through_seq; min_revision; max_revision; min_at; max_at }) in
    (match state with
     | "complete" -> Ok (Some (match folded_detail with None -> Complete_history | Some f -> Complete_with_retention f))
     | "partial" ->
       let flag key = Result.map (Option.value ~default:false) (optional_bool_field obj key) in
       let* retention_applies = flag "retention_applies" in
       let* input_limited = flag "input_limited" in
       let* output_limited = flag "output_limited" in
       let* causes = optional_list_field obj "limit_causes" in
       let* limit_causes = decode_list "limit_causes" (function
         | `String "live_rows" -> Ok Live_rows | `String "live_bytes" -> Ok Live_bytes
         | `String "archive_rows" -> Ok Archive_rows | `String "archive_bytes" -> Ok Archive_bytes
         | `String "result_rows" -> Ok Result_rows | `String "result_bytes" -> Ok Result_bytes
         | _ -> Error "unknown memory history limit") causes in
       let* conflicting_sequences = optional_nonnegative_count obj "conflicting_sequences" in
       let* gaps = required_list_field obj "missing_sequences" in
       let* missing_sequences = decode_list "missing_sequences" (fun json ->
         let* first = required_nonnegative_int_field json "first" in
         let* last = required_nonnegative_int_field json "last" in
         if first < 1 || last < first then Error "invalid missing sequence range" else Ok (first, last)) gaps in
       let* unsequenced_in_window = required_nonnegative_int_field obj "unsequenced_in_window" in
       let* unplaced_in_revision_range = required_nonnegative_int_field obj "unplaced_in_revision_range" in
       let* unreadable_lines = required_nonnegative_int_field obj "unreadable_lines" in
       let* unresolved_successors = required_nonnegative_int_field obj "unresolved_successors" in
       let* snapshot_ahead = required_bool_field obj "snapshot_ahead" in
       let* snapshot_behind = required_bool_field obj "snapshot_behind" in
       Ok (Some (Partial_history { missing_sequences; unsequenced_in_window; unplaced_in_revision_range;
                                   folded_detail; retention_applies; input_limited; output_limited; limit_causes; conflicting_sequences;
                                   unreadable_lines; unresolved_successors; snapshot_ahead; snapshot_behind }))
     | other -> Error ("unknown keeper history coverage: " ^ other))

let decode_keeper_writer_status json =
  let* kind = required_nonblank_string json "kind" in
  match kind with
  | "none_in_process" -> Ok Keeper_writer_none_in_process
  | "no_writer" -> Ok Keeper_writer_none
  | "writer" ->
      let* row = required_object_field json "row" in
      let* state = decode_writer_state_string row "state" in
      let* available_act_tokens = optional_string_list row "available_acts" in
      let* snapshot_file = decode_snapshot_file_opt row in
      Ok (Keeper_writer_active { state; available_act_tokens; snapshot_file })
  | other -> Error (Printf.sprintf "unknown keeper writer_status kind %S" other)

let decode_world_revision_tick json =
  let* rev = required_nonnegative_int_field json "rev" in
  let* batch_id = required_nonblank_string json "batch_id" in
  let* fact_id = required_nonblank_string json "fact_id" in
  let* recorded_at = required_nonblank_string json "recorded_at" in
  let* op = required_nonblank_string json "op" in
  Ok { rev; batch_id; fact_id; recorded_at; op }

let decode_world_change_entry json =
  let* claim_id = optional_nonblank_string json "claim_id" in
  let* author_keeper = optional_nonblank_string json "author_keeper" in
  let* seq = required_nonnegative_int_field json "seq" in
  let* batch_id = required_nonblank_string json "batch_id" in
  let* fact_id = required_nonblank_string json "fact_id" in
  let* summary = required_string_field json "summary" in
  let* recorded_at = required_nonblank_string json "recorded_at" in
  let* claim_text = optional_nonblank_string json "claim_text" in
  let payload = member "payload" json in
  Ok { seq; batch_id; fact_id; summary; recorded_at; claim_id; author_keeper; claim_text; payload }

let decode_world_updated_entry json =
  let* claim_id = optional_nonblank_string json "claim_id" in
  let* author_keeper = optional_nonblank_string json "author_keeper" in
  let* seq = required_nonnegative_int_field json "seq" in
  let* fact_id = required_nonblank_string json "fact_id" in
  let* summary = required_string_field json "summary" in
  let* recorded_at = required_nonblank_string json "recorded_at" in
  let* before_text = optional_nonblank_string json "before_text" in
  let* claim_text = optional_nonblank_string json "claim_text" in
  let before = member "before" json in
  let after = member "after" json in
  Ok { seq; fact_id; summary; recorded_at; before_text; claim_id; author_keeper; claim_text; before; after }

let decode_world_change_history body =
  let* history = optional_object_field body "history" in
  match history with
  | None -> Ok None
  | Some history ->
      let* edge_changes = required_nonnegative_int_field history "edge_changes" in
      let* index_updates = required_nonnegative_int_field history "index_updates" in
      let* digest_commits = required_nonnegative_int_field history "digest_commits" in
      let* missing_evidence = required_nonnegative_int_field history "missing_evidence" in
      let* retained_from_seq = optional_int_field history "retained_from_seq" in
      Ok (Some { edge_changes; index_updates; digest_commits; missing_evidence; retained_from_seq })

let decode_memory_diff json =
  let* _, body = unwrap_v2_or_raw json in
  let* scope_obj = required_object_field body "scope" in
  let* scope_kind = required_nonblank_string scope_obj "kind" in
  let* scope =
    match scope_kind with
    | "world" -> Ok Scope_world
    | "keeper" ->
        let* keeper = required_nonblank_string scope_obj "keeper" in
        Ok (Scope_keeper keeper)
    | other -> Error (Printf.sprintf "unknown memory diff scope %S" other)
  in
  let* range_obj = required_object_field body "range" in
  let* range = decode_diff_range range_obj in
  let* heat_obj = required_object_field body "retrieval_heat" in
  let* retrieval_heat = decode_retrieval_heat heat_obj in
  let* counts_obj = required_object_field body "counts" in
  let* diff_body =
    match scope with
    | Scope_keeper _ ->
        let* total_facts_now =
          required_nonnegative_int_field counts_obj "total_facts_now"
        in
        let* added_c = required_nonnegative_int_field counts_obj "added" in
        let* updated_c = required_nonnegative_int_field counts_obj "updated" in
        let* retracted_c =
          required_nonnegative_int_field counts_obj "retracted"
        in
        let* invalidated_c =
          required_nonnegative_int_field counts_obj "invalidated"
        in
        let* journal_failures_in_window =
          required_nonnegative_int_field counts_obj "journal_failures_in_window"
        in
        let* journal_quarantines_in_window =
          required_nonnegative_int_field counts_obj
            "journal_quarantines_in_window"
        in
        let* history_coverage = decode_keeper_history_coverage body in
        let* undecodable_journal_lines =
          required_nonnegative_int_field counts_obj "undecodable_journal_lines"
        in
        let* rev_items = required_list_field body "revisions" in
        let* revisions =
          decode_list "revisions" decode_revision_tick rev_items
        in
        let* added_items = required_list_field body "added" in
        let* added = decode_list "added" decode_fact_entry added_items in
        let* updated_items = required_list_field body "updated" in
        let* updated = decode_list "updated" decode_updated_fact updated_items in
        let* retracted_items = required_list_field body "retracted" in
        let* retracted =
          decode_list "retracted" decode_retracted_fact retracted_items
        in
        let* inv_items = required_list_field body "invalidated" in
        let* invalidated =
          decode_list "invalidated" decode_invalidated_fact inv_items
        in
        let* writer_status =
          match optional_object_field body "writer_status" with
          | Ok None -> Ok None
          | Ok (Some ws) ->
              let* decoded = decode_keeper_writer_status ws in
              Ok (Some decoded)
          | Error _ as err -> err
        in
        Ok
          (Keeper_diff
             {
               counts =
                 {
                   total_facts_now;
                   added = added_c;
                   updated = updated_c;
                   retracted = retracted_c;
                   invalidated = invalidated_c;
                   journal_failures_in_window;
                   journal_quarantines_in_window;
                   undecodable_journal_lines;
                   history_coverage;
                 };
               revisions;
               added;
               updated;
               retracted;
               invalidated;
               writer_status;
             })
    | Scope_world ->
        let* history = decode_world_change_history body in
        let* total_claims_now =
          required_nonnegative_int_field counts_obj "total_claims_now"
        in
        let* added_c = required_nonnegative_int_field counts_obj "added" in
        let* updated_c = required_nonnegative_int_field counts_obj "updated" in
        let* retracted_c =
          required_nonnegative_int_field counts_obj "retracted"
        in
        let* incomplete_batches =
          required_nonnegative_int_field counts_obj "incomplete_batches"
        in
        let* aborted_batches =
          required_nonnegative_int_field counts_obj "aborted_batches"
        in
        let* unparseable_timestamps =
          int_field_or body "unparseable_timestamps" ~default:0
        in
        let* rev_items = required_list_field body "revisions" in
        let* revisions =
          decode_list "revisions" decode_world_revision_tick rev_items
        in
        let* added_items = required_list_field body "added" in
        let* added = decode_list "added" decode_world_change_entry added_items in
        let* updated_items = required_list_field body "updated" in
        let* updated =
          decode_list "updated" decode_world_updated_entry updated_items
        in
        let* retracted_items = required_list_field body "retracted" in
        let* retracted =
          decode_list "retracted" decode_world_change_entry retracted_items
        in
        Ok
          (World_diff
             {
               counts =
                 {
                   total_claims_now;
                   added = added_c;
                   updated = updated_c;
                   retracted = retracted_c;
                   incomplete_batches;
                   aborted_batches;
                 };
               history;
               unparseable_timestamps;
               revisions;
               added;
               updated;
               retracted;
             })
  in
  Ok { scope; range; retrieval_heat; body = diff_body }

let encode_memory_act_request = function
  | Act_resume -> `Assoc [ ("action", `String "resume") ]
  | Act_adopt { observed } ->
      `Assoc [ ("action", `String "adopt"); ("observed", `String observed) ]
  | Act_restart_reading { observed } ->
      `Assoc
        [
          ("action", `String "restart_reading"); ("observed", `String observed);
        ]
  | Act_skip_item { turn_log; line } ->
      `Assoc
        [
          ("action", `String "skip_item");
          ( "target"
          , `Assoc
              [
                ("kind", `String "unreadable_unit");
                ("turn_log", `String turn_log);
                ("line", `Int line);
              ] );
        ]
  | Act_skip_line { offset } ->
      (* [server_dashboard_http_keeper_memory_act.ml] parses integer ["offset"]. *)
      `Assoc [ ("action", `String "skip_line"); ("offset", `Int offset) ]

let decode_memory_act_answer ~status_code json =
  match status_code with
  | 200 ->
      let* st = decode_writer_state_string json "store" in
      Ok (Memory_act_done st)
  | 409 ->
      let* code = required_nonblank_string json "code" in
      let* detail = optional_nonblank_string json "stopped" in
      Ok (Memory_act_refused { code; detail })
  | 400 ->
      let* msg = required_nonblank_string json "error" in
      Ok (Memory_act_invalid msg)
  | 503 -> Ok Memory_act_no_writer
  | other ->
      Error
        (Printf.sprintf "unexpected status code %d for keeper memory act" other)

type compaction_internals = {
  present : bool;
  epoch_count : int;
  archived_turns_count : int;
  anchor_bytes : int;
  latest_epoch_id : int option;
  covers_through_turn : string option;
  archived_epochs_through : int option;
  observations_count : int option;
  read_error : string option;
}

type canonical_turns_internals = {
  present : bool;
  turn_count : int;
  latest_turn_id : string option;
  latest_runtime_kind : string option;
  latest_runtime_id : string option;
  compaction_watermark_seq : int option;
  compaction_watermark_epoch : int option;
  history_resets_count : int;
  latest_reset_at_unix : float option;
  read_error : string option;
}

type memory_digest_internals = {
  present : bool;
  revision : int option;
  digest_sha256 : string option;
  bytes : int;
  fact_count : int;
  derived_count : int;
}

type librarian_molt_internals = {
  writer_kind : string;
  writer_state : string option;
  pending_molt_kind : string option;
  pending_molt_categories : string list;
  available_act_tokens : string list;
}

type memory_os_internals = {
  keeper : string;
  compaction : compaction_internals;
  canonical_turns : canonical_turns_internals;
  memory_digest : memory_digest_internals;
  librarian_molt : librarian_molt_internals;
}

let decode_memory_os_internals json =
  let* _, body = unwrap_v2_or_raw json in
  let* keeper = required_nonblank_string body "keeper" in
  let* comp_obj = required_object_field body "compaction" in
  let* comp_present = required_bool_field comp_obj "present" in
  let* epoch_count = required_nonnegative_int_field comp_obj "epoch_count" in
  let* archived_turns_count =
    required_nonnegative_int_field comp_obj "archived_turns_count"
  in
  let* anchor_bytes = required_nonnegative_int_field comp_obj "anchor_bytes" in
  let* latest_epoch_id = optional_int_field comp_obj "latest_epoch_id" in
  let* covers_through_turn =
    optional_nonblank_string comp_obj "covers_through_turn"
  in
  let* archived_epochs_through =
    optional_int_field comp_obj "archived_epochs_through"
  in
  let* observations_count = optional_nonnegative_count_field comp_obj "observations_count" in
  let* comp_read_error = optional_nonblank_string comp_obj "read_error" in
  let* turns_obj = required_object_field body "canonical_turns" in
  let* turns_present = required_bool_field turns_obj "present" in
  let* turn_count = required_nonnegative_int_field turns_obj "turn_count" in
  let* latest_turn_id = optional_nonblank_string turns_obj "latest_turn_id" in
  let* latest_runtime_kind =
    optional_nonblank_string turns_obj "latest_runtime_kind"
  in
  let* latest_runtime_id =
    optional_nonblank_string turns_obj "latest_runtime_id"
  in
  let* compaction_watermark_seq =
    optional_int_field turns_obj "compaction_watermark_seq"
  in
  let* compaction_watermark_epoch =
    optional_int_field turns_obj "compaction_watermark_epoch"
  in
  let* history_resets_count =
    optional_nonnegative_count turns_obj "history_resets_count"
  in
  let* latest_reset_at_unix =
    decode_optional_timestamp_unix turns_obj "latest_reset_at"
  in
  let* turns_read_error = optional_nonblank_string turns_obj "read_error" in
  let* dig_obj = required_object_field body "memory_digest" in
  let* dig_present = required_bool_field dig_obj "present" in
  let* revision = optional_int_field dig_obj "revision" in
  let* digest_sha256 = optional_nonblank_string dig_obj "digest_sha256" in
  let* bytes = optional_nonnegative_count dig_obj "bytes" in
  let* fact_count = optional_nonnegative_count dig_obj "fact_count" in
  let* derived_count = optional_nonnegative_count dig_obj "derived_count" in
  let* molt_obj = required_object_field body "librarian_molt" in
  let* writer_kind = required_nonblank_string molt_obj "writer_kind" in
  let* writer_state = optional_nonblank_string molt_obj "writer_state" in
  let* pending_molt_kind =
    match optional_object_field molt_obj "pending_molt" with
    | Ok None -> Ok None
    | Ok (Some pm) -> (
        match optional_nonblank_string pm "kind" with
        | Ok (Some k) -> Ok (Some k)
        | Ok None -> Ok (Some "pending")
        | Error _ as err -> err)
    | Error _ -> optional_nonblank_string molt_obj "pending_molt"
  in
  let* pending_molt_categories =
    optional_string_list molt_obj "pending_molt_categories"
  in
  let* available_act_tokens = optional_string_list molt_obj "available_acts" in
  Ok
    {
      keeper;
      compaction =
        {
          present = comp_present;
          epoch_count;
          archived_turns_count;
          anchor_bytes;
          latest_epoch_id;
          covers_through_turn;
          archived_epochs_through;
          observations_count;
          read_error = comp_read_error;
        };
      canonical_turns =
        {
          present = turns_present;
          turn_count;
          latest_turn_id;
          latest_runtime_kind;
          latest_runtime_id;
          compaction_watermark_seq;
          compaction_watermark_epoch;
          history_resets_count;
          latest_reset_at_unix;
          read_error = turns_read_error;
        };
      memory_digest =
        {
          present = dig_present;
          revision;
          digest_sha256;
          bytes;
          fact_count;
          derived_count;
        };
      librarian_molt =
        {
          writer_kind;
          writer_state;
          pending_molt_kind;
          pending_molt_categories;
          available_act_tokens;
        };
    }
(* {1 Per-Keeper Memory Facts ([/api/v1/keepers/:name/memory-facts])} *)

type memory_fact_category =
  | Cat_code_change
  | Cat_fact
  | Cat_preference
  | Cat_blocker
  | Cat_goal
  | Cat_constraint
  | Cat_validated_approach
  | Cat_lesson
  | Cat_custom of string

type memory_fact_origin =
  | Origin_authored
  | Origin_injected

type memory_board_ref = {
  post_id : string;
  comment_id : string option;
}

type memory_derivation_ref = {
  rule_id : string;
  premise_ids : string list;
}

type memory_fact_basis =
  | Basis_observed
  | Basis_observed_board of memory_board_ref
  | Basis_derived of memory_derivation_ref list

type memory_retrieval_state =
  | Never_retrieved
  | Retrieved of {
      count : int;
      distinct_days : int;
      last_at_unix : float;
    }

type memory_search_turn = {
  search_turn_ref : Ids.Turn_ref.t;
  search_recorded_at : float;
  search_count : int;
}

type memory_search_history = Search_available | Search_partial | Search_absent | Search_unavailable

type memory_fact_events = {
  search_turns : memory_search_turn list;
  retrieval : memory_retrieval_state;
  retracted_count : int;
  revised_from : string list;
}

type keeper_ordinary_fact = {
  memory_id : string;
  claim : string;
  category : memory_fact_category;
  origin : memory_fact_origin;
  basis : memory_fact_basis;
  first_seen_unix : float;
  last_seen_unix : float;
  merged_from : string list;
  events : memory_fact_events;
}

type keeper_support_invalidation = {
  memory_id : string;
  claim : string;
  basis : memory_fact_basis;
  missing_premise_ids : string list;
}

type keeper_ordinary_memory = {
  revision : int;
  snapshot_sha256 : string;
  updated_at_unix : float;
  facts : keeper_ordinary_fact list;
  support_invalidations : keeper_support_invalidation list;
}

type keeper_source_fact = {
  claim : string;
  first_seen_unix : float;
  path : string;
  sha256 : string;
}

type source_invalidation_reason =
  | Source_changed
  | Source_unavailable

type keeper_source_invalidation = {
  source_path : string;
  invalidated_at_unix : float;
  reason : source_invalidation_reason;
}

type keeper_source_memory = {
  revision : int;
  updated_at_unix : float;
  facts : keeper_source_fact list;
  invalidations : keeper_source_invalidation list;
}

type 'a memory_store_state =
  | Memory_store_read_error of string
  | Memory_store_absent
  | Memory_store_present of 'a

type keeper_memory_facts = {
  keeper : string;
  ordinary : keeper_ordinary_memory memory_store_state;
  source_bound : keeper_source_memory memory_store_state;
  search_history : memory_search_history option;
  events_unreadable_lines : int;
  events_read_error : string option;
}

let memory_fact_category_to_string = function
  | Cat_code_change -> "code_change"
  | Cat_fact -> "fact"
  | Cat_preference -> "preference"
  | Cat_blocker -> "blocker"
  | Cat_goal -> "goal"
  | Cat_constraint -> "constraint"
  | Cat_validated_approach -> "validated_approach"
  | Cat_lesson -> "lesson"
  | Cat_custom s -> s

let memory_fact_origin_to_string = function
  | Origin_authored -> "authored"
  | Origin_injected -> "injected"

let source_invalidation_reason_to_string = function
  | Source_changed -> "source_changed"
  | Source_unavailable -> "source_unavailable"

let is_valid_custom_category raw =
  let letter = function 'a' .. 'z' -> true | _ -> false in
  let word_char c = letter c || (c >= '0' && c <= '9') in
  let len = String.length raw in
  let rec valid i after_sep =
    if i = len then not after_sep
    else if word_char raw.[i] then valid (i + 1) false
    else if raw.[i] = '_' && not after_sep then valid (i + 1) true
    else false
  in
  len > 0 && letter raw.[0] && valid 1 false

let decode_memory_fact_category raw =
  match raw with
  | "code_change" -> Ok Cat_code_change
  | "fact" -> Ok Cat_fact
  | "preference" -> Ok Cat_preference
  | "blocker" -> Ok Cat_blocker
  | "goal" -> Ok Cat_goal
  | "constraint" -> Ok Cat_constraint
  | "validated_approach" -> Ok Cat_validated_approach
  | "lesson" -> Ok Cat_lesson
  | "all" | "source" | "dropped" ->
      Error (Printf.sprintf "forbidden fact category %S" raw)
  | other ->
      if is_valid_custom_category other then Ok (Cat_custom other)
      else Error (Printf.sprintf "invalid fact category %S" other)

let memory_fact_origin_of_string = function
  | "authored" -> Some Origin_authored
  | "injected" -> Some Origin_injected
  | _ -> None

let source_invalidation_reason_of_string = function
  | "source_changed" -> Some Source_changed
  | "source_unavailable" -> Some Source_unavailable
  | _ -> None

let decode_nonblank_string_list json key =
  let* raw_items = required_list_field json key in
  decode_list key
    (function
      | `String s ->
          if String.equal (String.trim s) "" then
            Error (Printf.sprintf "field %S contains blank string" key)
          else Ok s
      | other -> field_type_error key "non-blank string" other)
    raw_items

let decode_derivation_ref json =
  let* rule_id = required_nonblank_string json "rule_id" in
  let* premise_ids = decode_nonblank_string_list json "premise_ids" in
  if premise_ids = [] then
    Error "field \"premise_ids\" must not be empty"
  else Ok { rule_id; premise_ids }

let decode_memory_fact_basis json =
  let* kind = required_nonblank_string json "kind" in
  match kind with
  | "observed" -> (
      match optional_object_field json "board" with
      | Error _ as err -> err
      | Ok None -> Ok Basis_observed
      | Ok (Some board_obj) ->
          let* post_id = required_nonblank_string board_obj "post_id" in
          let* comment_id = optional_nonblank_string board_obj "comment_id" in
          Ok (Basis_observed_board { post_id; comment_id }))
  | "derived" ->
      let* raw_derivs = required_list_field json "derivations" in
      let* derivs =
        decode_list "basis.derivations" decode_derivation_ref raw_derivs
      in
      if derivs = [] then Error "basis.derivations must not be empty"
      else Ok (Basis_derived derivs)
  | other -> Error (Printf.sprintf "unknown memory fact basis kind %S" other)

let decode_search_turn json =
  let* raw = required_nonblank_string json "turn_ref" in
  let* search_turn_ref = Ids.Turn_ref.of_yojson (`String raw) in
  let* search_recorded_at = required_finite_float json "recorded_at" in
  let* search_count = required_nonnegative_int_field json "count" in
  if search_count = 0 then Error "expected positive search count"
  else Ok { search_turn_ref; search_recorded_at; search_count }

let decode_search_history body =
  match member "search_history" body with
  | `Null -> Ok None
  | raw ->
      let* source = required_nonblank_string raw "source" in
      let* scope = required_nonblank_string raw "scope" in
      let* status = required_nonblank_string raw "status" in
      let* unreadable = required_nonnegative_int_field raw "unreadable_rows" in
      let* unlinked = required_nonnegative_int_field raw "unlinked_searches" in
      if not (String.equal source "keeper_memory_search" && String.equal scope "current_decision_log") then
        Error "unexpected memory search history source"
      else match status with
      | "available" when unreadable = 0 && unlinked = 0 -> Ok (Some Search_available)
      | "available" | "partial" -> Ok (Some Search_partial)
      | "absent" -> Ok (Some Search_absent)
      | "unavailable" -> Ok (Some Search_unavailable)
      | _ -> Error "unknown memory search history status"

let decode_memory_fact_events json =
  let* search_turns =
    if has_field json "search_turns" then
      let* rows = required_list_field json "search_turns" in
      decode_list "search_turns" decode_search_turn rows
    else Ok []
  in
  let* retrieved_count =
    required_nonnegative_int_field json "retrieved_count"
  in
  let* retrieved_distinct_days =
    required_nonnegative_int_field json "retrieved_distinct_days"
  in
  let* last_retrieved_at =
    required_nullable_float_field json "last_retrieved_at"
  in
  let* retracted_count =
    required_nonnegative_int_field json "retracted_count"
  in
  let* revised_from = required_string_list json "revised_from" in
  let* retrieval =
    match retrieved_count, retrieved_distinct_days, last_retrieved_at with
    | 0, 0, None -> Ok Never_retrieved
    | c, d, Some t when c > 0 && d > 0 && d <= c && Float.is_finite t ->
        Ok (Retrieved { count = c; distinct_days = d; last_at_unix = t })
    | _ ->
        Error
          (Printf.sprintf
             "inconsistent retrieval events (count=%d, distinct_days=%d, \
              has_last=%b)"
             retrieved_count retrieved_distinct_days
             (Option.is_some last_retrieved_at))
  in
  Ok { retrieval; retracted_count; revised_from; search_turns }

let decode_keeper_ordinary_fact json =
  let* memory_id = required_nonblank_string json "memory_id" in
  let* claim = required_nonblank_string json "claim" in
  let* cat_raw = required_nonblank_string json "category" in
  let* category = decode_memory_fact_category cat_raw in
  let* origin =
    decode_enum ~field:"origin" memory_fact_origin_of_string json
  in
  let* first_seen_unix = required_finite_float json "first_seen" in
  let* last_seen_unix = required_finite_float json "last_seen" in
  let* basis_obj = required_object_field json "basis" in
  let* basis = decode_memory_fact_basis basis_obj in
  let* merged_from =
    if has_field json "merged_from" then
      decode_nonblank_string_list json "merged_from"
    else Ok []
  in
  let* events_obj = required_object_field json "events" in
  let* events = decode_memory_fact_events events_obj in
  Ok
    {
      memory_id;
      claim;
      category;
      origin;
      basis;
      first_seen_unix;
      last_seen_unix;
      merged_from;
      events;
    }

let decode_keeper_support_invalidation json =
  let* memory_id = required_nonblank_string json "memory_id" in
  let* claim = required_nonblank_string json "claim" in
  let* basis_obj = required_object_field json "basis" in
  let* basis = decode_memory_fact_basis basis_obj in
  let* missing_premise_ids =
    decode_nonblank_string_list json "missing_premise_ids"
  in
  if missing_premise_ids = [] then
    Error "field \"missing_premise_ids\" must not be empty"
  else Ok { memory_id; claim; basis; missing_premise_ids }

let decode_ordinary_memory_state json =
  if has_field json "read_error" then
    let* err_msg = required_nonblank_string json "read_error" in
    Ok (Memory_store_read_error err_msg)
  else
    let* present = required_bool_field json "present" in
    if not present then Ok Memory_store_absent
    else
      let* revision = required_nonnegative_int_field json "revision" in
      let* snapshot_sha256 = required_nonblank_string json "snapshot_sha256" in
      let* updated_at_unix = required_finite_float json "updated_at" in
      let* raw_facts = required_list_field json "facts" in
      let* facts =
        decode_list "ordinary.facts" decode_keeper_ordinary_fact raw_facts
      in
      let* raw_invs = required_list_field json "support_invalidations" in
      let* support_invalidations =
        decode_list "ordinary.support_invalidations"
          decode_keeper_support_invalidation raw_invs
      in
      Ok
        (Memory_store_present
           {
             revision;
             snapshot_sha256;
             updated_at_unix;
             facts;
             support_invalidations;
           })

let decode_keeper_source_fact json =
  let* claim = required_nonblank_string json "claim" in
  let* first_seen_unix = required_finite_float json "first_seen" in
  let* path = required_nonblank_string json "path" in
  let* sha256 = required_nonblank_string json "sha256" in
  Ok { claim; first_seen_unix; path; sha256 }

let decode_keeper_source_invalidation json =
  let* source_path = required_nonblank_string json "source_path" in
  let* invalidated_at_unix = required_finite_float json "invalidated_at" in
  let* reason =
    decode_enum ~field:"reason" source_invalidation_reason_of_string json
  in
  Ok { source_path; invalidated_at_unix; reason }

let decode_source_memory_state json =
  if has_field json "read_error" then
    let* err_msg = required_nonblank_string json "read_error" in
    Ok (Memory_store_read_error err_msg)
  else
    let* present = required_bool_field json "present" in
    if not present then Ok Memory_store_absent
    else
      let* revision = required_nonnegative_int_field json "revision" in
      let* updated_at_unix = required_finite_float json "updated_at" in
      let* raw_facts = required_list_field json "facts" in
      let* facts =
        decode_list "source_bound.facts" decode_keeper_source_fact raw_facts
      in
      let* raw_invs = required_list_field json "invalidations" in
      let* invalidations =
        decode_list "source_bound.invalidations"
          decode_keeper_source_invalidation raw_invs
      in
      Ok (Memory_store_present { revision; updated_at_unix; facts; invalidations })

let decode_keeper_memory_facts json =
  let* _, body = unwrap_v2_or_raw json in
  let* keeper = required_nonblank_string body "keeper" in
  let* ord_obj = required_object_field body "ordinary" in
  let* ordinary = decode_ordinary_memory_state ord_obj in
  let* src_obj = required_object_field body "source_bound" in
  let* source_bound = decode_source_memory_state src_obj in
  let* search_history = decode_search_history body in
  let* events_unreadable_lines =
    required_nonnegative_int_field body "events_unreadable_lines"
  in
  let* events_read_error =
    required_nullable_nonblank_string_field body "events_read_error"
  in
  Ok
    {
      keeper;
      ordinary;
      source_bound;
      search_history;
      events_unreadable_lines;
      events_read_error;
    }

(* {1 Per-Keeper Memory Evolution / Activity ([/api/v1/keepers/:name/memory-journal?activity=1])} *)

type memory_activity_kind =
  | Activity_created
  | Activity_reobserved
  | Activity_revised
  | Activity_absorbed
  | Activity_retracted
  | Activity_removed
  | Activity_invalidated
  | Activity_relation_unavailable

type memory_activity_fact = {
  memory_id : string;
  claim : string option;
}

type memory_activity_event = {
  identity : string;
  recorded_at_unix : float;
  revision : int;
  kind : memory_activity_kind;
  before : memory_activity_fact list;
  after : memory_activity_fact list;
  reason : string option;
}

type keeper_memory_activity = {
  keeper : string;
  limit : int;
  journal_lines : int;
  undecodable_lines : int;
  events : memory_activity_event list;
  notes : string list;
}

let memory_activity_kind_rank = function
  | Activity_created -> 0
  | Activity_reobserved -> 1
  | Activity_revised -> 2
  | Activity_absorbed -> 3
  | Activity_retracted -> 4
  | Activity_removed -> 5
  | Activity_invalidated -> 6
  | Activity_relation_unavailable -> 7

let equal_memory_activity_kind a b =
  Int.equal (memory_activity_kind_rank a) (memory_activity_kind_rank b)

let memory_activity_kind_to_string = function
  | Activity_created -> "created"
  | Activity_reobserved -> "reobserved"
  | Activity_revised -> "revised"
  | Activity_absorbed -> "absorbed"
  | Activity_retracted -> "retracted"
  | Activity_removed -> "removed"
  | Activity_invalidated -> "invalidated"
  | Activity_relation_unavailable -> "relation_unavailable"

let memory_activity_kind_of_string = function
  | "created" -> Some Activity_created
  | "reobserved" -> Some Activity_reobserved
  | "revised" -> Some Activity_revised
  | "absorbed" -> Some Activity_absorbed
  | "retracted" -> Some Activity_retracted
  | "removed" -> Some Activity_removed
  | "invalidated" -> Some Activity_invalidated
  | "relation_unavailable" -> Some Activity_relation_unavailable
  | _ -> None

let decode_memory_activity_fact json =
  let* memory_id = required_nonblank_string json "memory_id" in
  let* claim = required_nullable_nonblank_string_field json "claim" in
  Ok { memory_id; claim }

let validate_activity_event_shape (ev : memory_activity_event) =
  let complete facts =
    List.for_all
      (fun (f : memory_activity_fact) -> Option.is_some f.claim)
      facts
  in
  let has_before = ev.before <> [] in
  let has_after = ev.after <> [] in
  let has_reason =
    match ev.reason with
    | Some r -> not (String.equal (String.trim r) "")
    | None -> false
  in
  match ev.kind with
  | Activity_created ->
      if (not has_before) && has_after && complete ev.after then Ok ()
      else
        Error
          "created activity event requires empty before and non-empty complete \
           after"
  | Activity_reobserved | Activity_revised | Activity_absorbed ->
      if has_before && has_after && complete ev.before && complete ev.after then
        Ok ()
      else
        Error
          (Printf.sprintf
             "%s activity event requires non-empty complete before and after"
             (memory_activity_kind_to_string ev.kind))
  | Activity_retracted | Activity_removed | Activity_invalidated ->
      if has_before && (not has_after) && complete ev.before then Ok ()
      else
        Error
          (Printf.sprintf
             "%s activity event requires non-empty complete before and empty \
              after"
             (memory_activity_kind_to_string ev.kind))
  | Activity_relation_unavailable ->
      if has_before && complete ev.before && has_reason then Ok ()
      else
        Error
          "relation_unavailable activity event requires non-empty complete \
           before and a non-blank reason"

let decode_memory_activity_event json =
  let* identity = required_nonblank_string json "identity" in
  let* recorded_at_unix = decode_timestamp_unix json "recorded_at" in
  let* () =
    if Float.is_finite recorded_at_unix && recorded_at_unix >= 0.0 then Ok ()
    else
      Error
        (Printf.sprintf "field \"recorded_at\" must be finite and >= 0, got %g"
           recorded_at_unix)
  in
  let* revision = required_nonnegative_int_field json "revision" in
  let* kind = decode_enum ~field:"kind" memory_activity_kind_of_string json in
  let* raw_before = required_list_field json "before" in
  let* before = decode_list "before" decode_memory_activity_fact raw_before in
  let* raw_after = required_list_field json "after" in
  let* after = decode_list "after" decode_memory_activity_fact raw_after in
  let* reason = required_nullable_nonblank_string_field json "reason" in
  let ev =
    { identity; recorded_at_unix; revision; kind; before; after; reason }
  in
  let* () = validate_activity_event_shape ev in
  Ok ev

let ensure_unique_activity_identities events =
  let seen = Hashtbl.create (max 16 (List.length events)) in
  let rec loop = function
    | [] -> Ok ()
    | (ev : memory_activity_event) :: rest ->
        if Hashtbl.mem seen ev.identity then
          Error (Printf.sprintf "duplicate activity event identity %S" ev.identity)
        else begin
          Hashtbl.add seen ev.identity ();
          loop rest
        end
  in
  loop events

let decode_keeper_memory_activity json =
  let* _, body = unwrap_v2_or_raw json in
  let* keeper = required_nonblank_string body "keeper" in
  let* undecodable_lines =
    required_nonnegative_int_field body "undecodable_lines"
  in
  let* act_obj = required_object_field body "activity" in
  let* limit = required_int_field act_obj "limit" in
  let* () =
    if limit > 0 then Ok ()
    else Error (Printf.sprintf "activity.limit must be > 0, got %d" limit)
  in
  let* journal_lines = required_nonnegative_int_field act_obj "journal_lines" in
  let* () =
    if journal_lines <= limit then Ok ()
    else
      Error
        (Printf.sprintf "activity.journal_lines (%d) exceeds activity.limit (%d)"
           journal_lines limit)
  in
  let* raw_events = required_list_field act_obj "events" in
  let* events =
    decode_list "activity.events" decode_memory_activity_event raw_events
  in
  let* () = ensure_unique_activity_identities events in
  let* notes = required_string_list act_obj "notes" in
  Ok { keeper; limit; journal_lines; undecodable_lines; events; notes }

(* {1 Fleet Keeper Memory Health ([/api/v1/dashboard/keeper-memory-health])} *)

type memory_health_alert_severity =
  | Alert_warn
  | Alert_error

type memory_health_alert = {
  code : string;
  severity : memory_health_alert_severity;
  target : string;
  label : string;
  message : string;
}

type keeper_memory_health_row = {
  keeper_id : string;
  revision : int;
  updated_at_unix : float option;
  facts : int;
  observed_facts : int;
  derived_facts : int;
  support_invalidations : int;
  snapshot_bytes : int;
  added : int;
  removed : int;
  snapshot_present : bool;
  age_bins : int array option;
  facts_by_hour : (float * int) list;
  librarian_failures : int;
  vision_ingest_errors : int;
  read_error : string option;
  source_revision : int;
  source_facts : int;
  source_invalidations : int;
  source_snapshot_bytes : int;
  source_snapshot_present : bool;
  source_read_error : string option;
  alerts : memory_health_alert list;
}

type keeper_memory_health_fleet = {
  schema : string;
  generated_at_unix : float;
  keepers : keeper_memory_health_row list;
}

let memory_health_alert_severity_of_string = function
  | "warn" -> Some Alert_warn
  | "error" -> Some Alert_error
  | _ -> None

let decode_memory_health_alert json =
  let* code = required_nonblank_string json "code" in
  let* severity =
    decode_enum ~field:"severity" memory_health_alert_severity_of_string json
  in
  let* target = required_nonblank_string json "target" in
  let* label = required_string_field json "label" in
  let* message = required_string_field json "message" in
  Ok { code; severity; target; label; message }

let decode_age_bins_opt json =
  let* raw = required_member json "age_bins" in
  match raw with
  | `Null -> Ok None
  | `List xs ->
      if List.length xs <> 24 then
        Error
          (Printf.sprintf "field \"age_bins\" must have 24 bins, got %d"
             (List.length xs))
      else
        let* vals =
          decode_list "age_bins"
            (function
              | `Int n when n >= 0 -> Ok n
              | `Int n ->
                  Error (Printf.sprintf "age_bins entry must be >= 0, got %d" n)
              | other -> field_type_error "age_bins" "non-negative int" other)
            xs
        in
        Ok (Some (Array.of_list vals))
  | other -> field_type_error "age_bins" "array of 24 ints or null" other

let decode_facts_by_hour_point json =
  let* recorded_at = required_finite_float json "recorded_at" in
  let* facts = required_nonnegative_int_field json "facts" in
  Ok (recorded_at, facts)

let decode_keeper_memory_health_row json =
  let* keeper_id = required_nonblank_string json "keeper_id" in
  let* revision = required_nonnegative_int_field json "revision" in
  let* updated_at_unix = required_nullable_float_field json "updated_at" in
  let* () =
    match updated_at_unix with
    | Some t when not (Float.is_finite t) ->
        Error "field \"updated_at\" must be finite"
    | Some _ | None -> Ok ()
  in
  let* facts = required_nonnegative_int_field json "facts" in
  let* observed_facts = required_nonnegative_int_field json "observed_facts" in
  let* derived_facts = required_nonnegative_int_field json "derived_facts" in
  let* support_invalidations =
    required_nonnegative_int_field json "support_invalidations"
  in
  let* snapshot_bytes = required_nonnegative_int_field json "snapshot_bytes" in
  let* added = required_nonnegative_int_field json "added" in
  let* removed = required_nonnegative_int_field json "removed" in
  let* snapshot_present = required_bool_field json "snapshot_present" in
  let* age_bins = decode_age_bins_opt json in
  let* raw_fbh = required_list_field json "facts_by_hour" in
  let* facts_by_hour =
    decode_list "facts_by_hour" decode_facts_by_hour_point raw_fbh
  in
  let* librarian_failures =
    required_nonnegative_int_field json "librarian_failures"
  in
  let* vision_ingest_errors =
    required_nonnegative_int_field json "vision_ingest_errors"
  in
  let* read_error = required_nullable_nonblank_string_field json "read_error" in
  let* source_revision = required_nonnegative_int_field json "source_revision" in
  let* source_facts = required_nonnegative_int_field json "source_facts" in
  let* source_invalidations =
    required_nonnegative_int_field json "source_invalidations"
  in
  let* source_snapshot_bytes =
    required_nonnegative_int_field json "source_snapshot_bytes"
  in
  let* source_snapshot_present =
    required_bool_field json "source_snapshot_present"
  in
  let* source_read_error =
    required_nullable_nonblank_string_field json "source_read_error"
  in
  let* raw_alerts = required_list_field json "alerts" in
  let* alerts = decode_list "alerts" decode_memory_health_alert raw_alerts in
  Ok
    {
      keeper_id;
      revision;
      updated_at_unix;
      facts;
      observed_facts;
      derived_facts;
      support_invalidations;
      snapshot_bytes;
      added;
      removed;
      snapshot_present;
      age_bins;
      facts_by_hour;
      librarian_failures;
      vision_ingest_errors;
      read_error;
      source_revision;
      source_facts;
      source_invalidations;
      source_snapshot_bytes;
      source_snapshot_present;
      source_read_error;
      alerts;
    }

let memory_health_alert_severity_to_string = function
  | Alert_warn -> "warn"
  | Alert_error -> "error"

let memory_health_fleet_totals (fleet : keeper_memory_health_fleet) =
  List.fold_left
    (fun (tf, ti, ta, tw, te) (row : keeper_memory_health_row) ->
      let w, e =
        List.fold_left
          (fun (w, e) (al : memory_health_alert) ->
            match al.severity with
            | Alert_warn -> (w + 1, e)
            | Alert_error -> (w, e + 1))
          (0, 0) row.alerts
      in
      ( tf + row.facts
      , ti + row.support_invalidations
      , ta + List.length row.alerts
      , tw + w
      , te + e ))
    (0, 0, 0, 0, 0) fleet.keepers

let decode_keeper_memory_health_fleet json =
  let* _, body = unwrap_v2_or_raw json in
  let* schema = required_nonblank_string body "schema" in
  let* () =
    if String.equal schema "keeper.memory_os.current_health.v19" then Ok ()
    else
      Error
        (Printf.sprintf
           "unsupported keeper memory health schema %S (expected \
            \"keeper.memory_os.current_health.v19\")"
           schema)
  in
  let* generated_at_unix = required_finite_float body "generated_at" in
  let* keepers =
    if has_field body "keepers" then
      let* raw_rows = required_list_field body "keepers" in
      decode_list "keepers" decode_keeper_memory_health_row raw_rows
    else if has_field body "keeper" then
      match required_member body "keeper" with
      | Error _ as err -> err
      | Ok `Null -> Ok []
      | Ok row_json ->
          let* row = decode_keeper_memory_health_row row_json in
          Ok [ row ]
    else missing_field "keepers"
  in
  Ok { schema; generated_at_unix; keepers }

(* [PUT /api/v1/wiki/:slug] answers in the v2 envelope with the action it
   took, the revision it wrote, and the journal or index writes that failed
   after the page itself was saved ([put_page_json] in
   server_dashboard_http_wiki.ml). It carries no rendered page. *)
type wiki_put_action =
  | Wiki_page_created
  | Wiki_page_updated

type wiki_put_result = {
  action : wiki_put_action;
  revision : int;
  warnings : string list;
}

let wiki_put_action_of_string = function
  | "created" -> Some Wiki_page_created
  | "updated" -> Some Wiki_page_updated
  | _ -> None

let decode_wiki_put_result json =
  let* _, body = unwrap_v2_or_raw json in
  let* action = decode_enum ~field:"action" wiki_put_action_of_string body in
  let* revision = required_nonnegative_int_field body "revision" in
  let* warnings = required_string_list body "warnings" in
  Ok { action; revision; warnings }

let decode_keeper_memory_health_single json =
  let* fleet = decode_keeper_memory_health_fleet json in
  Ok (List.nth_opt fleet.keepers 0)

(* --- Workspace Memory Ledger, Context & Keeper Journal --- *)

let workspace_memory_ledger_path = Workspace_memory_ledger_graphql_query.get_path
let workspace_memory_context_path =
  Workspace_memory_context_graphql_query.get_path

let keeper_memory_journal_path ~keeper ?(limit = 50) ?(activity = true) () =
  Printf.sprintf "/api/v1/keepers/%s/memory-journal?limit=%d%s"
    (percent_encode keeper) (max 1 limit)
    (if activity then "&activity=1" else "")

type workspace_ledger_fact = {
  claim_text : string option;
  disposition_kind : string;
  disposition_detail : string option;
  source_state : string;
}

type workspace_memory_ledger = {
  status : string;
  ledger_sha256 : string option;
  claims : (string * string) list;
  conflicts : (string * string) list;
  facts : workspace_ledger_fact list;
}

type workspace_context_obs =
  | Ctx_missing
  | Ctx_unavailable of string
  | Ctx_available of { revision : int; fact_count : int }

type workspace_context_keeper = {
  keeper_id : string;
  ordinary : workspace_context_obs;
  source_bound : workspace_context_obs;
}

(* A failed Keeper inventory leaves no Keeper rows, so the two cases do not
   share a list. *)
type workspace_context_discovery =
  | Discovery_available of workspace_context_keeper list
  | Discovery_unavailable of string

type workspace_memory_context = {
  generated_at : float;
  discovery : workspace_context_discovery;
}

type memory_journal_entry = {
  structural_id : string;
  ok : bool;
  outcome : string option;
  recorded_at : float option;
  revision : int option;
  source_kind : string option;
  added : int;
  removed : int;
  retained : int;
  invalidated : int;
  error : string option;
}

type journal_activity_event = {
  identity : string;
  recorded_at : float;
  revision : int;
  kind : string;
  before_claims : string list;
  after_claims : string list;
  reason : string option;
}

type keeper_memory_journal = {
  keeper : string;
  returned : int;
  undecodable_lines : int;
  entries : memory_journal_entry list;
  activity_events : journal_activity_event list;
  activity_notes : string list;
}

let int_or_zero_k json key =
  match optional_int_field json key with
  | Ok (Some v) -> v
  | Ok None | Error _ -> 0

let float_or_zero_k json key =
  match optional_finite_float json key with
  | Ok (Some v) -> v
  | Ok None | Error _ -> 0.0

let ledger_status_word = function
  | Workspace_memory_ledger_graphql_t.MISSING -> "missing"
  | Workspace_memory_ledger_graphql_t.AVAILABLE -> "available"

let ledger_source_state_word = function
  | Workspace_memory_ledger_graphql_t.PRESENT -> "present"
  | Workspace_memory_ledger_graphql_t.ABSENT -> "absent"
  | Workspace_memory_ledger_graphql_t.UNAVAILABLE -> "unavailable"

let ledger_disposition_kind_word = function
  | Workspace_memory_ledger_graphql_t.CLAIM -> "claim"
  | Workspace_memory_ledger_graphql_t.CONFLICT -> "conflict"
  | Workspace_memory_ledger_graphql_t.EXCLUDED -> "excluded"

let nonblank_ledger_text = function
  | None -> None
  | Some text ->
      let trimmed = String.trim text in
      if String.equal trimmed "" then None else Some trimmed

let decode_workspace_ledger_fact (fact : Workspace_memory_ledger_graphql_t.fact)
    =
  {
    claim_text = nonblank_ledger_text fact.current_claim;
    disposition_kind = ledger_disposition_kind_word fact.disposition.kind;
    disposition_detail = nonblank_ledger_text (Some fact.disposition.detail);
    source_state = ledger_source_state_word fact.source_state;
  }

(* A ledger row's id names it on screen, so a blank one is a malformed reply. *)
let decode_workspace_ledger_entry ~what
    (entry : Workspace_memory_ledger_graphql_t.entry) =
  match nonblank_ledger_text (Some entry.id) with
  | Some id -> Ok (id, entry.text)
  | None -> Error (what ^ " has a blank id")

let decode_workspace_memory_ledger json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Workspace_memory_ledger_graphql_t.query_root) =
    try
      Ok
        (Workspace_memory_ledger_graphql_j.query_root_of_string
           (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("workspace memory ledger GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("workspace memory ledger GraphQL JSON error: " ^ msg)
  in
  let ledger = root.Workspace_memory_ledger_graphql_t.workspace_memory_ledger in
  let* claims =
    decode_list "claims" (decode_workspace_ledger_entry ~what:"claim")
      ledger.claims
  in
  let* conflicts =
    decode_list "conflicts" (decode_workspace_ledger_entry ~what:"conflict")
      ledger.conflicts
  in
  Ok
    {
      status = ledger_status_word ledger.status;
      ledger_sha256 = nonblank_ledger_text ledger.ledger_sha256;
      claims;
      conflicts;
      facts = List.map decode_workspace_ledger_fact ledger.facts;
    }

let decode_workspace_context_obs = function
  | Workspace_memory_context_graphql_t.WorkspaceMemoryContextStoreMissing _ ->
      Ctx_missing
  | Workspace_memory_context_graphql_t.WorkspaceMemoryContextStoreUnavailable
      { detail } ->
      Ctx_unavailable detail
  | Workspace_memory_context_graphql_t.WorkspaceMemoryContextStoreAvailable
      { revision; fact_count } ->
      Ctx_available { revision; fact_count }

(* A Keeper's id names its row, so a blank one is a malformed reply. *)
let decode_workspace_context_keeper
    (keeper : Workspace_memory_context_graphql_t.keeper) =
  let keeper_id = String.trim keeper.keeper_id in
  if String.equal keeper_id "" then Error "keeper has a blank keeperId"
  else
    Ok
      {
        keeper_id;
        ordinary = decode_workspace_context_obs keeper.ordinary;
        source_bound = decode_workspace_context_obs keeper.source_bound;
      }

let decode_workspace_memory_context json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Workspace_memory_context_graphql_t.query_root) =
    try
      Ok
        (Workspace_memory_context_graphql_j.query_root_of_string
           (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("workspace memory context GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("workspace memory context GraphQL JSON error: " ^ msg)
  in
  let context = root.Workspace_memory_context_graphql_t.workspace_memory_context in
  let* discovery =
    match context.discovery with
    | Workspace_memory_context_graphql_t.WorkspaceMemoryContextDiscovered
        { keepers } ->
        let* keepers =
          decode_list "keepers" decode_workspace_context_keeper keepers
        in
        Ok (Discovery_available keepers)
    | Workspace_memory_context_graphql_t.WorkspaceMemoryContextDiscoveryFailed
        { detail } ->
        Ok (Discovery_unavailable detail)
  in
  Ok { generated_at = context.generated_at; discovery }

let decode_memory_journal_entry json =
  let structural_id =
    match optional_string_field json "structural_id" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> ""
  in
  let ok =
    match optional_bool_field json "ok" with
    | Ok (Some b) -> b
    | Ok None | Error _ -> true
  in
  let* outcome = optional_nonblank_string json "outcome" in
  let* recorded_at = optional_finite_float json "recorded_at" in
  let* revision = optional_int_field json "revision" in
  let source_kind =
    match optional_object_field json "source" with
    | Ok (Some s) -> (
        match optional_nonblank_string s "kind" with Ok v -> v | Error _ -> None)
    | Ok None | Error _ -> None
  in
  let count_list_or_int obj key =
    match member key obj with
    | `List xs -> List.length xs
    | `Int n -> n
    | `Float f -> int_of_float f
    | _ -> 0
  in
  let added, removed, retained, invalidated =
    match optional_object_field json "change" with
    | Ok (Some c) ->
        ( count_list_or_int c "added",
          count_list_or_int c "removed",
          int_or_zero_k c "retained",
          count_list_or_int c "invalidated" )
    | Ok None | Error _ -> (0, 0, 0, 0)
  in
  let* error = optional_nonblank_string json "error" in
  Ok
    {
      structural_id;
      ok;
      outcome;
      recorded_at;
      revision;
      source_kind;
      added;
      removed;
      retained;
      invalidated;
      error;
    }

let extract_claim_texts json key =
  match optional_list_field json key with
  | Error _ -> []
  | Ok items ->
      List.filter_map
        (fun item ->
          match optional_nonblank_string item "claim" with
          | Ok (Some c) -> Some c
          | Ok None | Error _ -> None)
        items

let decode_journal_activity_event json =
  let identity =
    match optional_string_field json "identity" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> ""
  in
  let recorded_at = float_or_zero_k json "recorded_at" in
  let revision = int_or_zero_k json "revision" in
  let* kind = required_nonblank_string json "kind" in
  let before_claims = extract_claim_texts json "before" in
  let after_claims = extract_claim_texts json "after" in
  let* reason = optional_nonblank_string json "reason" in
  Ok { identity; recorded_at; revision; kind; before_claims; after_claims; reason }

let decode_keeper_memory_journal json =
  let* _, body = unwrap_v2_or_raw json in
  let* keeper = required_nonblank_string body "keeper" in
  let returned = int_or_zero_k body "returned" in
  let undecodable_lines = int_or_zero_k body "undecodable_lines" in
  let* entry_items = optional_list_field body "entries" in
  let* entries = decode_list "entries" decode_memory_journal_entry entry_items in
  let* activity_events, activity_notes =
    match optional_object_field body "activity" with
    | Error _ as err -> err
    | Ok None -> Ok ([], [])
    | Ok (Some act) ->
        let* ev_items = optional_list_field act "events" in
        let* events =
          decode_list "activity.events" decode_journal_activity_event ev_items
        in
        let* notes = optional_string_list act "notes" in
        Ok (events, notes)
  in
  Ok
    {
      keeper;
      returned;
      undecodable_lines;
      entries;
      activity_events;
      activity_notes;
    }

type board_sort =
  | Sort_recent
  | Sort_hot
  | Sort_trending
  | Sort_updated
  | Sort_discussed

let all_board_sorts =
  [ Sort_recent; Sort_hot; Sort_trending; Sort_updated; Sort_discussed ]

let board_sort_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "recent" -> Some Sort_recent
  | "hot" -> Some Sort_hot
  | "trending" -> Some Sort_trending
  | "updated" -> Some Sort_updated
  | "discussed" -> Some Sort_discussed
  | _ -> None

let board_sort_to_string = function
  | Sort_recent -> "recent"
  | Sort_hot -> "hot"
  | Sort_trending -> "trending"
  | Sort_updated -> "updated"
  | Sort_discussed -> "discussed"

let equal_board_sort a b =
  match (a, b) with
  | Sort_recent, Sort_recent
  | Sort_hot, Sort_hot
  | Sort_trending, Sort_trending
  | Sort_updated, Sort_updated
  | Sort_discussed, Sort_discussed ->
      true
  | Sort_recent, (Sort_hot | Sort_trending | Sort_updated | Sort_discussed)
  | Sort_hot, (Sort_recent | Sort_trending | Sort_updated | Sort_discussed)
  | Sort_trending, (Sort_recent | Sort_hot | Sort_updated | Sort_discussed)
  | Sort_updated, (Sort_recent | Sort_hot | Sort_trending | Sort_discussed)
  | Sort_discussed, (Sort_recent | Sort_hot | Sort_trending | Sort_updated) ->
      false

let next_board_sort = function
  | Sort_recent -> Sort_hot
  | Sort_hot -> Sort_trending
  | Sort_trending -> Sort_updated
  | Sort_updated -> Sort_discussed
  | Sort_discussed -> Sort_recent
