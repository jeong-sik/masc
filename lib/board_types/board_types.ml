(** Board - MASC Internal Board (Mastodon-style federation ready)

    Zero-tolerance implementation:
    - ID validation (no path traversal)
    - TTL optional (0 = permanent, default)
    - Explicit persistence errors
    - Cryptographic IDs (no prediction)
    - Atomic writes (no corruption)
    - Automatic sweeper (no manual cleanup)

    Eio Best Practices:
    - Switch.on_release for cleanup (not Fun.protect)
    - Structured concurrency

    @since 0.5.0
*)

(** {1 Error Types - No Silent Failures} *)

type board_error =
  | Invalid_id of string
  | Post_not_found of string
  | Comment_not_found of string
  | Io_error of string
  | Validation_error of string
  | Already_voted of string
  | Already_exists of string
  | Unauthorized of string
    (** Actor attempted an owner-gated mutation (e.g. editing a post they
        do not own). Distinct from [Validation_error] so callers can map it
        to a 403-class rejection rather than a generic input error. *)
  | Recipient_lookup_failed of string
    (** The declared-recipient lookup could not answer for a name in the
        text: a Keeper's settings could not be read, or two Keepers claim one
        alias. The write is refused and nothing is stored. *)
  [@@deriving show]

(* Complete-source reads distinguish unavailable data from absent rows. *)
type board_read_error =
  | Read_invalid_id of string
  | Read_post_not_found of string
  | Read_comment_not_found of string
  | Read_source_unavailable of board_error
  [@@deriving show]

let board_error_of_read_error = function
  | Read_invalid_id detail -> Invalid_id detail
  | Read_post_not_found post_id -> Post_not_found post_id
  | Read_comment_not_found comment_id -> Comment_not_found comment_id
  | Read_source_unavailable _ -> Io_error "Board data is unavailable."

(** {1 Safe ID Module - Parse Don't Validate} *)

(* Shared regex for alphanumeric ID validation (Post_id, Sub_board_id).
   One [Re.compile] DFA build for both. [Comment_id]
   is stricter: it accepts only the shape its own [generate] mints. *)
let alphanumeric_id_re = Re.Pcre.re {|^[a-zA-Z0-9_-]+$|} |> Re.compile

module Post_id : sig
  type t
  val of_string : string -> (t, board_error) result
  val of_string_for_read : string -> (t, board_read_error) result
  val to_string : t -> string
  val generate : unit -> t
  val json_schema_pattern : string
end = struct
  type t = string

  (* Only alphanumeric, dash, underscore. Max [max_len] chars. The length
     bound is one constant so [of_string] and [json_schema_pattern] cannot
     drift: a schema that advertised a different bound would reject an id the
     parser accepts, which is the mismatch this pattern exists to prevent. *)
  let valid_pattern = alphanumeric_id_re
  let max_len = 64

  let json_schema_pattern = Printf.sprintf "^[a-zA-Z0-9_-]{1,%d}$" max_len

  let parse s =
    let s = String.trim s in
    let len = String.length s in
    if len >= 1 && len <= max_len && Re.execp valid_pattern s then Ok s
    else Error (Printf.sprintf "Invalid post_id: %s" s)

  let of_string s = Result.map_error (fun detail -> Invalid_id detail) (parse s)
  let of_string_for_read s = Result.map_error (fun detail -> Read_invalid_id detail) (parse s)

  let to_string t = t

  let generate () = Random_id.prefixed ~prefix:"p-" ~bytes:16
end

module Comment_id : sig
  type t
  val of_string : string -> (t, board_error) result
  val of_string_for_read : string -> (t, board_read_error) result
  val to_string : t -> string
  val generate : unit -> t
  val accepted_format : string
  val json_schema_pattern : string
end = struct
  type t = string

  (* [generate] is the only minter, so the parser accepts exactly what it
     mints: the ["c-"] prefix followed by [2 * random_bytes] lowercase hex
     characters. A keeper that invents a comment id (["c-placeholder"],
     ["BUILDER_A_DONE"]: 109 of the 134 masc_board_comment_vote calls in
     August 2026, #29457) is refused here with the accepted shape instead of
     reaching the store as a lookup that can only miss. *)
  let prefix = "c-"
  let random_bytes = 16
  let hex_length = 2 * random_bytes
  let accepted_format = Printf.sprintf "%s<%d lowercase hex>" prefix hex_length
  let json_schema_pattern = Printf.sprintf "^%s[0-9a-f]{%d}$" prefix hex_length
  let valid_pattern = Re.Pcre.re json_schema_pattern |> Re.compile

  let parse s =
    let s = String.trim s in
    if Re.execp valid_pattern s then Ok s
    else
      Error
        (Printf.sprintf
           "Invalid comment_id %S; expected %s, the id masc_board_post_get \
            and masc_board_comment return"
           s accepted_format)

  let of_string s = Result.map_error (fun detail -> Invalid_id detail) (parse s)
  let of_string_for_read s = Result.map_error (fun detail -> Read_invalid_id detail) (parse s)

  let to_string t = t

  let generate () = Random_id.prefixed ~prefix ~bytes:random_bytes
end

module Deletion_id : sig
  type t
  val of_string : string -> (t, board_error) result
  val to_string : t -> string
  val generate : unit -> t
end = struct
  type t = string
  let prefix = "d-"
  let random_bytes = 16
  let length = String.length prefix + (2 * random_bytes)
  let pattern = Re.Pcre.re (Printf.sprintf "^%s[0-9a-f]{%d}$" prefix (2 * random_bytes)) |> Re.compile
  let of_string text =
    if String.length text = length && Re.execp pattern text then Ok text
    else Error (Invalid_id "Invalid Board deletion decision ID.")
  let to_string id = id
  let generate () = Random_id.prefixed ~prefix ~bytes:random_bytes
end

module Author_change_id = struct
  type t = string
  let of_string = Random_id.parse_uuid_v7
  let to_string (id : t) = id
  let generate = Random_id.uuid_v7
end

module Agent_id : sig
  type t
  val parse : string -> (t, board_error) result
  val of_string : string -> (t, board_error) result
  val to_string : t -> string
  val compare : t -> t -> int
end = struct
  type t = string

  let compare = String.compare

  (* SSOT: [Validation.Id_shape] owns the agent id shape. This module carried
     its own copy and drifted twice -- #8625 raised the length cap by hand to
     match, #8633 re-widened the pattern by hand to match -- each time catching
     up after the fact. It now delegates, so the two cannot disagree again, and
     board inherits the path-separator and traversal checks it never had. *)
  let from_shape = function
    | Ok id -> Ok (Validation.Id_shape.to_string id)
    | Error reason -> Error (Validation_error (Printf.sprintf "Invalid agent_id: %s" reason))

  let parse s =
    Validation.Id_shape.parse (String.trim s) |> from_shape

  let of_string s =
    Validation.Id_shape.validate (String.trim s) |> from_shape

  let to_string t = t
end

module Direct_submission = struct
  module Hash = Digestif.SHA256

  type id = string
  let of_string = Random_id.parse_uuid_v7
  type t = Publish of id | Recover of id
  type receipt = { key : Hash.t; request : Hash.t }

  let digest fields =
    Hash.digest_string (Yojson.Safe.to_string (`List fields))

  let receipt (Publish id | Recover id) ~author ~title ~body ~hearth ~targets =
    let agent a = `String (Agent_id.to_string a) in
    let key = digest [agent author; `String id] in
    let board = match hearth with None -> `Null | Some name -> `String name in
    let readers = List.sort_uniq Agent_id.compare targets |> List.map agent in
    (* Bind the original text to this send even if the author edits it later.
       The random id never has to travel in a post read response. *)
    let request =
      digest [`String (Hash.to_hex key); `String title; `String body; board; `List readers]
    in
    { key; request }

  let same_key a b = Hash.equal a.key b.key
  let same_request a b = same_key a b && Hash.equal a.request b.request

  let to_yojson receipt : Yojson.Safe.t =
    `List [`String (Hash.to_hex receipt.key); `String (Hash.to_hex receipt.request)]

  let parse text =
    match Hash.consistent_of_hex_opt text with
    | Some hash when String.equal text (Hash.to_hex hash) -> Some hash
    | Some _ | None -> None

  let of_yojson (json : Yojson.Safe.t) =
    match json with
    | `List [`String key; `String request] ->
      Option.bind (parse key) (fun key ->
        Option.map (fun request -> { key; request }) (parse request))
    | `Assoc _ | `List _ | `String _ | `Null | `Bool _ | `Int _ | `Float _ | `Intlit _ ->
      None
end

(** {1 Types with Mandatory TTL} *)

type visibility =
  | Public      (* Visible to federation *)
  | Unlisted    (* Not in feeds, but accessible *)
  | Internal    (* This MASC instance only *)
  | Direct      (* Mentioned agents only *)

type audience =
  | Targets of Agent_id.t list
  | Broadcast
  | Thread_participants
  | Discoverable
(** Closed routing authority for Board mutations. [Targets] contains exact
    typed Board identities, not Keeper identities; MASC may project those
    identities into Keeper lanes without making Board depend on Keeper. *)

type post_kind =
  | Human_post
  | Automation_post
  | System_post

(* Typed provenance of a board post — which keeper turn produced
   it and through which channel. A first-class field that a real index can
   key on (no meta_json substring scan).

   [source] is the channel's [Surface_ref.lane_label] string, NOT a typed
   [Surface_ref.t]: Surface_ref lives in the [masc] umbrella, which depends on
   [masc_board], so referencing the typed variant here would form a cycle.

   [turn_ref] is the turn-level join key.
   All sub-fields optional; an all-[None] origin is represented as [origin = None]. *)
type post_origin = {
  turn_ref: Ids.Turn_ref.t option;
  source: string option;
}

(* Constructor for a keeper-authored post's origin. A keeper post
   is the output of a specific keeper turn, so [turn_ref] is the turn-level join
   key and [source] names the producing channel (e.g. "keeper_speech",
   "keeper_alert"). [turn_ref] stays optional so callers that cannot reach a
   mint-once-safe turn reference still set [source] (origin present, turn_ref
   absent) rather than fabricating one. *)
let keeper_authored_origin ?turn_ref ~source () : post_origin =
  { turn_ref; source = Some source }

type post_close_state = {
  closed_by: Agent_id.t;
  closed_at: float;
  successor_id: Post_id.t option;
  summary: string option;
}

type post = {
  id: Post_id.t;
  author: Agent_id.t;
  title: string;
  body: string;
  post_kind: post_kind;
  meta_json: Yojson.Safe.t option;
  visibility: visibility;
  audience: audience option; (* None means no recorded audience; never infer it on read. *)
  direct_submission: Direct_submission.receipt option;
  created_at: float;
  content_updated_at: float; (* Last title, body or author change. *)
  author_change_id: Author_change_id.t option;
  updated_at: float;   (* Last activity: vote, comment, edit *)
  expires_at: float;   (* 0.0 is permanent; the sweeper removes only a positive time already past. *)
  votes_up: int;
  votes_down: int;
  reply_count: int;
  pinned: bool;              (* Operator-curated pin (owner-gated): floats the post to the top of its category *)
  hearth: string option;     (* Topic category within the Board *)
  thread_id: string option;  (* Linked Conversation thread *)
  origin: post_origin option; (* Originating turn / channel provenance *)
  closed: post_close_state option; (* None = open; absent key on read = open *)
  attachment_ids: string list; (* Canonical att_<64hex> ids; absent key on read = [] *)
}

let supports_direct_submission (post : post) =
  match post.visibility with
  | Public | Internal | Unlisted -> false
  | Direct ->
    match post.post_kind with
    | System_post | Automation_post -> false
    | Human_post ->
      match post.audience with
      | Some (Targets (_ :: _)) -> true
      | Some (Targets [] | Thread_participants | Broadcast | Discoverable) | None -> false

let record_author_change post =
  { post with author_change_id = Some (Author_change_id.generate ()) }

type comment_intake =
  | Takes_comments
  | Closed_to_comments of post_close_state

type comment = {
  id: Comment_id.t;
  post_id: Post_id.t;
  parent_id: Comment_id.t option;
  author: Agent_id.t;
  content: string;
  audience: audience option; (* None means no recorded audience; never infer it on read. *)
  created_at: float;
  expires_at: float;   (* MANDATORY *)
  votes_up: int;
  votes_down: int;
  attachment_ids: string list; (* Canonical att_<64hex> ids; absent key on read = [] *)
}

type source_completeness =
  | Source_complete
  | Source_incomplete of board_error

type comments_observation = {
  comments : comment list;
  completeness : source_completeness;
}

type publication = Published | Recovered

type post_creation = {
  publication: publication;
  post: post;
  audience: audience;
  unresolved: string list;
}

type comment_creation = {
  comment: comment;
  audience: audience;
  unresolved: string list;
}

type reaction_target_type =
  | Reaction_post
  | Reaction_comment

type reaction_target =
  | Reaction_post_target of Post_id.t
  | Reaction_comment_target of Comment_id.t

let reaction_target_type_of_target = function
  | Reaction_post_target _ -> Reaction_post
  | Reaction_comment_target _ -> Reaction_comment

let reaction_target_id_to_string = function
  | Reaction_post_target id -> Post_id.to_string id
  | Reaction_comment_target id -> Comment_id.to_string id

let reaction_target_equal a b =
  match a, b with
  | Reaction_post_target x, Reaction_post_target y ->
    String.equal (Post_id.to_string x) (Post_id.to_string y)
  | Reaction_comment_target x, Reaction_comment_target y ->
    String.equal (Comment_id.to_string x) (Comment_id.to_string y)
  | ( Reaction_post_target _, Reaction_comment_target _
    | Reaction_comment_target _, Reaction_post_target _ ) ->
    false

let reaction_target_of_string target_type target_id =
  match target_type with
  | Reaction_post ->
    Result.map (fun id -> Reaction_post_target id) (Post_id.of_string target_id)
  | Reaction_comment ->
    Result.map
      (fun id -> Reaction_comment_target id)
      (Comment_id.of_string target_id)

type reaction = {
  target: reaction_target;
  user_id: Agent_id.t;
  emoji: string;
  created_at: float;
}

type reaction_summary = {
  emoji: string;
  count: int;
  reacted: bool;
  recent_user_ids: Agent_id.t list;
}

type reaction_toggle_result = {
  post_id : Post_id.t;
  target: reaction_target;
  user_id: Agent_id.t;
  emoji: string;
  reacted: bool;
  summary: reaction_summary list;
}

type reaction_set_outcome =
  | Reaction_updated of reaction_toggle_result
  | Reaction_unchanged of reaction_toggle_result

(** {1 SubBoard — Named spaces within the board} *)

module Sub_board_id : sig
  type t
  val of_string : string -> (t, board_error) result
  val to_string : t -> string
  val generate : unit -> t
end = struct
  type t = string

  let valid_pattern = alphanumeric_id_re

  let of_string s =
    let s = String.trim s in
    let len = String.length s in
    if len >= 1 && len <= 64 && Re.execp valid_pattern s then Ok s
    else Error (Invalid_id (Printf.sprintf "Invalid sub_board_id: %s" s))

  let to_string t = t

  let generate () = Random_id.prefixed ~prefix:"sb-" ~bytes:16
end

(* The text a sub-board is stored under and the text a caller names it with
   are both read here, so a board made as "Design" answers to "Design". *)
module Sub_board_slug : sig
  type t = private string
  val of_string : string -> (t, board_error) result
end = struct
  type t = string

  let valid_pattern = Re.Pcre.re {|^[a-z0-9][a-z0-9_-]*$|} |> Re.compile
  let max_len = 64

  let of_string s =
    let slug = String.lowercase_ascii (String.trim s) in
    if String.length slug <= max_len && Re.execp valid_pattern slug then Ok slug
    else
      Error
        (Validation_error
           (Printf.sprintf
              "Invalid sub-board slug %S: must be 1-%d lowercase alphanumeric/-/_"
              slug max_len))
end

type sub_board_access =
  | Open
  | Members_only
  | Owner_only
[@@deriving enumerate]

type sub_board = {
  id: Sub_board_id.t;
  slug: string;
  name: string;
  description: string;
  owner: Agent_id.t;
  members: Agent_id.t list;
  access: sub_board_access;
  created_at: float;
  post_count: int;
}

(* An id and a slug can be spelled the same, so the id is asked first. *)
let find_sub_board ~board_of_id ~id_of_slug reference =
  let by_id =
    match Sub_board_id.of_string reference with
    | Ok id -> board_of_id (Sub_board_id.to_string id)
    | Error _ -> None
  in
  let found =
    match by_id with
    | Some _ -> by_id
    | None ->
      (match Sub_board_slug.of_string reference with
       | Ok slug -> Option.bind (id_of_slug (slug :> string)) board_of_id
       | Error _ -> None)
  in
  Option.to_result found
    ~none:(Invalid_id (Printf.sprintf "Sub-board not found: %s" reference))

type sub_board_description_edit =
  | Keep_description
  | Clear_description
  | Set_description of string

(** {1 Read pagination and sweeper defaults} *)

module Limits = struct
  (* The default read is the newest comments, not the oldest: a reader that
     does not know a thread yet wants its tail, and the body travels with it.
     A caller that wants the head names comment_offset=0. *)
  let default_comment_page_limit = 20
  let max_comment_page_limit = 100
  let default_ttl_hours = 0    (* 0 = permanent (no expiry) *)
  let sweeper_interval_sec = 10
  let sweeper_batch_size = 100
end

module Comment_page = struct
  type anchor = Exact | After

  let anchor_name = function
    | Exact -> "comment_id"
    | After -> "after_comment_id"
  ;;

  type start =
    | From_offset of int
    | Latest
    | Tail
    | By_id of anchor * Comment_id.t

  type request =
    { start : start
    ; limit : int
    }

  type argument =
    | Comment_offset
    | Comment_limit
    | Comment_tail
    | Id_argument of anchor

  type request_error =
    | Arguments_not_an_object
    | Not_an_integer of
        { argument : argument
        ; given : string
        }
    | Not_a_string of
        { argument : argument
        ; given : string
        }
    | Not_a_comment_id of anchor * string
    | Negative_offset of int
    | Limit_out_of_bounds of int
    | Tail_out_of_bounds of int
    | Conflicting_arguments of
        { given : argument
        ; conflicts_with : argument
        }

  let argument_name = function
    | Comment_offset -> "comment_offset"
    | Comment_limit -> "comment_limit"
    | Comment_tail -> "comment_tail"
    | Id_argument anchor -> anchor_name anchor
  ;;

  (* Every argument a request reads, by the name a call spells. A page
     selection that travels beside its bytes (a verifier's source cursor) is
     these members of the call and no others. *)
  let argument_names =
    List.map argument_name
      [ Comment_offset; Comment_limit; Comment_tail; Id_argument After; Id_argument Exact ]
  ;;

  let integer_argument (fields : (string * Yojson.Safe.t) list) argument =
    match List.assoc_opt (argument_name argument) fields with
    | None -> Ok None
    | Some (`Int value) -> Ok (Some value)
    | Some ((`Null | `Bool _ | `Intlit _ | `Float _ | `String _ | `Assoc _ | `List _) as value)
      ->
      Error (Not_an_integer { argument; given = Json_util.kind_name value })
  ;;

  (* The id is parsed here, where the call arrives, so a read never looks up
     an id the store could not have minted. *)
  let comment_id_argument (fields : (string * Yojson.Safe.t) list) anchor =
    match List.assoc_opt (anchor_name anchor) fields with
    | None -> Ok None
    | Some (`String raw) ->
      (match Comment_id.of_string raw with
       | Ok comment_id -> Ok (Some comment_id)
       | Error _ -> Error (Not_a_comment_id (anchor, raw)))
    | Some ((`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) as value)
      ->
      Error (Not_a_string { argument = Id_argument anchor; given = Json_util.kind_name value })
  ;;

  let bounded_limit = function
    | None -> Ok Limits.default_comment_page_limit
    | Some limit when limit < 1 || limit > Limits.max_comment_page_limit ->
      Error (Limit_out_of_bounds limit)
    | Some limit -> Ok limit
  ;;

  let conflict given conflicts_with = Error (Conflicting_arguments { given; conflicts_with })

  (* The starting point is unique. A tail count and an exact comment also
     fix the page size. An unnamed start keeps the newest comments. *)
  let request_of_args (args : Yojson.Safe.t) =
    match args with
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      Error Arguments_not_an_object
    | `Assoc fields ->
      let open Result.Syntax in
      let* offset = integer_argument fields Comment_offset in
      let* limit = integer_argument fields Comment_limit in
      let* tail = integer_argument fields Comment_tail in
      let* after = comment_id_argument fields After in
      let* exact = comment_id_argument fields Exact in
      (match exact, tail, after, offset, limit with
       | Some _, Some _, _, _, _ -> conflict (Id_argument Exact) Comment_tail
       | Some _, None, Some _, _, _ -> conflict (Id_argument Exact) (Id_argument After)
       | Some _, None, None, Some _, _ -> conflict (Id_argument Exact) Comment_offset
       | Some _, None, None, None, Some _ -> conflict (Id_argument Exact) Comment_limit
       | Some id, None, None, None, None -> Ok { start = By_id (Exact, id); limit = 1 }
       | None, Some _, Some _, _, _ -> conflict Comment_tail (Id_argument After)
       | None, Some _, None, Some _, _ -> conflict Comment_tail Comment_offset
       | None, Some _, None, None, Some _ -> conflict Comment_tail Comment_limit
       | None, Some count, None, None, None ->
         (* 0 asks for the post body with no comments: the [Latest] page is
            then empty and the body still travels (task-1820 D2 rows). A count
            of 1 or more names the end of the thread: [Tail]. *)
         if count < 0 || count > Limits.max_comment_page_limit
         then Error (Tail_out_of_bounds count)
         else if count = 0
         then Ok { start = Latest; limit = count }
         else Ok { start = Tail; limit = count }
       | None, None, Some _, Some _, _ -> conflict (Id_argument After) Comment_offset
       | None, None, Some comment_id, None, limit ->
         let* limit = bounded_limit limit in
         Ok { start = By_id (After, comment_id); limit }
       | None, None, None, Some offset, _ when offset < 0 -> Error (Negative_offset offset)
       | None, None, None, Some offset, limit ->
         let* limit = bounded_limit limit in
         Ok { start = From_offset offset; limit }
       | None, None, None, None, limit ->
         let* limit = bounded_limit limit in
         Ok { start = Latest; limit })
  ;;

  let request_error_to_string = function
    | Arguments_not_an_object -> "the arguments must be a JSON object"
    | Not_an_integer { argument; given } ->
      Printf.sprintf "%s must be an integer (got %s)" (argument_name argument) given
    | Not_a_string { argument; given } ->
      Printf.sprintf "%s must be a string (got %s)" (argument_name argument) given
    | Not_a_comment_id (anchor, raw) ->
      Printf.sprintf
        "%s %S is not a comment id. Expected %s, the id a thread \
         page prints beside each comment"
        (anchor_name anchor)
        raw
        Comment_id.accepted_format
    | Negative_offset offset ->
      Printf.sprintf "comment_offset must be 0 or greater (got %d)" offset
    | Limit_out_of_bounds limit ->
      Printf.sprintf
        "comment_limit must be between 1 and %d (got %d)"
        Limits.max_comment_page_limit
        limit
    | Tail_out_of_bounds count ->
      Printf.sprintf
        "comment_tail must be between 0 and %d (got %d)"
        Limits.max_comment_page_limit
        count
    | Conflicting_arguments { given; conflicts_with } ->
      Printf.sprintf
        "%s cannot be sent with %s: %s"
        (argument_name given)
        (argument_name conflicts_with)
        (match conflicts_with with
         | Comment_limit ->
           (match given with
            | Comment_tail -> "comment_tail is already the number of comments to read."
            | Id_argument Exact -> "comment_id selects exactly one comment."
            | Id_argument After | Comment_offset | Comment_limit -> "Send only one page size.")
         | Comment_offset | Comment_tail | Id_argument _ ->
           "each one says where the page starts. Send only one of them.")
  ;;

  type 'a page =
    { offset : int
    ; items : 'a list
    ; total : int
    ; next_offset : int option
    }

  type 'a t =
    | Page of 'a page
    | Offset_out_of_range of
        { requested : int
        ; total : int
        }
    | Comment_not_found of
        { anchor : anchor
        ; comment_id : Comment_id.t
        ; total : int
        }

  let newest items : _ page =
    let total = List.length items in
    let offset = max 0 (total - Limits.max_comment_page_limit) in
    { offset; items = List.drop offset items; total; next_offset = None }
  ;;

  let accept_every_page (_ : 'a page) = true

  let select ?(fits = accept_every_page) ~comment_id_of (request : request) items =
    let total = List.length items in
    let page_of ~first ~count =
      let taken = List.filteri (fun index _ -> index >= first && index < first + count) items in
      let reached = first + List.length taken in
      { offset = first
      ; items = taken
      ; total
      ; next_offset = (if reached < total then Some reached else None)
      }
    in
    (* A page never stops before its first item, so one item is always taken
       and the search starts above it. The rest is a halving search for the
       longest page [fits] accepts: rendering a candidate costs as much as the
       page is large, and extending one item at a time rendered it once per
       comment. *)
    let longest_count ~most page_of_count =
      let rec longest_fitting low high best =
        if low > high
        then best
        else (
          let midpoint = low + ((high - low) / 2) in
          if fits (page_of_count midpoint)
          then longest_fitting (midpoint + 1) high midpoint
          else longest_fitting low (midpoint - 1) best)
      in
      match most with
      | 0 -> 0
      | 1 -> 1
      | _ -> longest_fitting 2 most 1
    in
    let forward first =
      let count =
        longest_count
          ~most:(min request.limit (total - first))
          (fun count -> page_of ~first ~count)
      in
      Page (page_of ~first ~count)
    in
    let is_wanted wanted item =
      match comment_id_of item with
      | Some id -> String.equal id (Comment_id.to_string wanted)
      | None -> false
    in
    match request.start with
    (* [total] is the end of the thread: an empty page that names the
       thread's size. Only an offset past it names nothing. *)
    | From_offset offset when offset > total ->
      Offset_out_of_range { requested = offset; total }
    | From_offset offset -> forward offset
    (* Expiry can shift the whole thread between a search and a read.
       Resolve the id against this read before selecting one item or its successors. *)
    | By_id (anchor, wanted) ->
      (match List.find_index (is_wanted wanted) items with
       | Some index -> forward (match anchor with Exact -> index | After -> index + 1)
       | None -> Comment_not_found { anchor; comment_id = wanted; total })
    (* The page ends at the thread's end and grows backwards, so a page the
       budget cuts keeps the newest comments and names where it starts. *)
    | Latest | Tail ->
      let count =
        longest_count
          ~most:(min request.limit total)
          (fun count -> page_of ~first:(total - count) ~count)
      in
      Page (page_of ~first:(total - count) ~count)
  ;;

  (* [Latest] and [Tail] take the same branch of [select]: they differ only in
     whether the caller named the end of the thread. *)
  let same_page (a : request) (b : request) =
    Int.equal a.limit b.limit
    && (match a.start, b.start with
        | (Latest | Tail), (Latest | Tail) -> true
        | From_offset x, From_offset y -> Int.equal x y
        | By_id (Exact, x), By_id (Exact, y)
        | By_id (After, x), By_id (After, y) ->
          String.equal (Comment_id.to_string x) (Comment_id.to_string y)
        | By_id (Exact, _), By_id (After, _)
        | By_id (After, _), By_id (Exact, _)
        | (Latest | Tail), (From_offset _ | By_id _)
        | From_offset _, (Latest | Tail | By_id _)
        | By_id _, (Latest | Tail | From_offset _) -> false)
  ;;

  module Position = struct
    type t =
      { offset : int
      ; returned : int
      ; total : int
      ; next_offset : int option
      ; next_after_comment_id : Comment_id.t option
      }

    let of_page (page : 'a page) =
      { offset = page.offset
      ; returned = List.length page.items
      ; total = page.total
      ; next_offset = page.next_offset
      ; next_after_comment_id = None
      }
    ;;

    let of_comments (page : comment page) =
      let position = of_page page in
      match position.next_offset with
      | None -> position
      | Some _ ->
        (* Use selection order, before the formatter nests replies or the
           next read drops an expired comment earlier in this thread. *)
        let last = List.fold_left (fun _ (c : comment) -> Some c.id) None page.items in
        { position with next_after_comment_id = last }
    ;;

    let to_yojson position =
      let fields =
        [ "offset", `Int position.offset
        ; "returned", `Int position.returned
        ; "total", `Int position.total
        ; "has_more", `Bool (Option.is_some position.next_offset)
        ; ( "next_offset"
          , match position.next_offset with
            | Some next -> `Int next
            | None -> `Null )
        ]
      in
      match position.next_after_comment_id with
      | None -> `Assoc fields
      | Some id ->
        `Assoc (("next_after_comment_id", `String (Comment_id.to_string id)) :: fields)
    ;;

    let int_field fields name =
      match List.assoc_opt name fields with
      | Some (`Int value) -> Some value
      | Some (`Null | `Bool _ | `Intlit _ | `Float _ | `String _ | `Assoc _ | `List _)
      | None -> None
    ;;

    let of_yojson (json : Yojson.Safe.t) =
      match json with
      | `Assoc fields ->
        (match int_field fields "offset", int_field fields "returned", int_field fields "total" with
         | Some offset, Some returned, Some total ->
           let make next_offset next_after_comment_id =
             Some { offset; returned; total; next_offset; next_after_comment_id }
           in
           (match List.assoc_opt "next_offset" fields, List.assoc_opt "next_after_comment_id" fields with
            | Some (`Int next), None -> make (Some next) None
            | (Some `Null | None), None -> make None None
            | Some (`Int next), Some (`String value)
              when offset >= 0 && next > offset && next < total && returned = next - offset
                   && List.assoc_opt "has_more" fields = Some (`Bool true) ->
              (match Comment_id.of_string value with
               | Ok id when String.equal value (Comment_id.to_string id) ->
                 make (Some next) (Some id)
               | Ok _ | Error _ -> None)
            | _ -> None)
         | (None | Some _), _, _ -> None)
      | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None
    ;;

    let line position =
      match position.returned with
      | 0 ->
        (match position.total with
         | 0 -> "[no comments]"
         | total ->
           Printf.sprintf
             "[no comments from offset %d: the thread has %d now.]"
             position.offset
             total)
      | returned ->
        let following =
          match position.next_offset, position.next_after_comment_id with
          | Some next, Some id ->
            let later = position.total - next in
            Printf.sprintf
              " %d later comment%s. Check for corrections with the same post_id and after_comment_id=%s."
              later (if later = 1 then "" else "s") (Comment_id.to_string id)
          | Some next, None -> Printf.sprintf " Read the rest with comment_offset=%d." next
          | None, _ -> " No comments after this page."
        in
        (* The newest page has no forward cursor, but it may have older
           comments. Name a non-overlapping page immediately before this
           one; repeating the hint walks to offset zero without rereading
           the newest slice. A budget-shortened page uses its actual size. *)
        let preceding =
          if position.offset = 0
          then ""
          else
            let count = min position.offset returned in
            Printf.sprintf
              " Read earlier with comment_offset=%d and comment_limit=%d."
              (position.offset - count)
              count
        in
        Printf.sprintf
          "[comments %d-%d of %d.%s%s]"
          position.offset
          (position.offset + returned - 1)
          position.total
          following
          preceding
    ;;

    let metadata_key = "masc.comment_page"
    let to_metadata position = `Assoc [ metadata_key, to_yojson position ]

    let of_metadata (metadata : Yojson.Safe.t option) =
      match metadata with
      | Some (`Assoc fields) ->
        (match List.assoc_opt metadata_key fields with
         | Some json -> of_yojson json
         | None -> None)
      | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _)
      | None -> None
    ;;
  end
end

(** {1 Vote Direction} *)

type vote_direction = Up | Down

(** {1 Incremental Hot-Post Index} *)

type hot_post_key =
  { net_vote : int
  ; created_at : float
  ; post_id : string
  }

let hot_post_key_of_post (p : post) : hot_post_key =
  { net_vote = p.votes_up - p.votes_down
  ; created_at = p.created_at
  ; post_id = Post_id.to_string p.id
  }
;;

let compare_hot_post_key (a : hot_post_key) (b : hot_post_key) : int =
  let cmp = Int.compare b.net_vote a.net_vote in
  if cmp <> 0
  then cmp
  else (
    let cmp = Float.compare b.created_at a.created_at in
    if cmp <> 0 then cmp else String.compare a.post_id b.post_id)
;;

module Hot_post_set = Set.Make (struct
    type t = hot_post_key

    let compare = compare_hot_post_key
  end)

type recent_post_key =
  { recent_created_at : float
  ; recent_post_id : string
  }

let recent_post_key_of_post (p : post) : recent_post_key =
  { recent_created_at = p.created_at
  ; recent_post_id = Post_id.to_string p.id
  }
;;

let compare_recent_post_key (a : recent_post_key) (b : recent_post_key) : int =
  let cmp = Float.compare b.recent_created_at a.recent_created_at in
  if cmp <> 0 then cmp else String.compare a.recent_post_id b.recent_post_id
;;

module Recent_post_set = Set.Make (struct
    type t = recent_post_key

    let compare = compare_recent_post_key
  end)

module Author_map = Map.Make (Agent_id)

let updated_post_key_of_post (post : post) = post.updated_at, Post_id.to_string post.id

module Updated_post_set = Set.Make (struct
  type t = float * string
  let compare (left_ts, left_id) (right_ts, right_id) =
    let order = Float.compare left_ts right_ts in
    if order <> 0 then order else String.compare left_id right_id
end)

(** {1 In-Memory Store} *)

type flusher_msg =
  | Flush
  | Sweep

module Source_file = struct
  type entry =
    | Absent
    | Present of {
        kind : Unix.file_kind;
        permissions : int;
        owner : int;
        group : int;
        device : int;
        inode : int;
        size : int;
        modified : float;
        changed : float;
        links : int;
      }
    | Uninspected of Unix.error

  type directory =
    | Directory_present of {
        kind : Unix.file_kind;
        permissions : int;
        owner : int;
        group : int;
        device : int;
        inode : int;
      }
    | Directory_absent of directory
    | Directory_uninspected of Unix.error

  type entries = { data : entry; lock : entry; directory : directory }

  type seen =
    | Unread
    | Read_at of entries
end

type posts_source_observation = {
  source_path : string;
  version : Fs_compat.Private_jsonl_version.t;
  workspace_observation : Board_workspace_binding.observation;
}

type posts_source_history =
  | No_observation
  | Posts_observed of posts_source_observation

type posts_row_error =
  | Invalid_posts_json of { line : int; detail : string }
  | Invalid_posts_row of { line : int }

type posts_source_file = Posts_file

type posts_source_stage =
  | Read_posts | Decode_posts | Encode_posts
  | Write_posts | Project_posts | Report_source

type posts_source_diagnostic =
  | File_diagnostic of {
      file : posts_source_file;
      error : Fs_compat.private_jsonl_transaction_error;
    }
  | Workspace_diagnostic of Board_workspace_binding.rejection
  | Posts_guard_diagnostic of Fs_compat.private_jsonl_guard_failure
  | Raised_diagnostic of {
      stage : posts_source_stage;
      exception_ : exn;
      backtrace : Printexc.raw_backtrace;
    }
(** One chronological trace for the current operation. Transaction entries
    retain their original primary/cleanup order; prior operations are not replayed. *)

type posts_source_failure =
  | Posts_not_observed
  | Posts_rows_rejected of posts_row_error list
  | Posts_transaction_failed of Fs_compat.private_jsonl_transaction_error
  | Posts_missing
  | Posts_source_binding_mismatch
  | Posts_policy_source_is_posts_source
  | Posts_workspace_binding_refused of Board_workspace_binding.rejection
  | Posts_raised of { exception_ : exn; backtrace : Printexc.raw_backtrace }

type posts_unsettled_write_kind =
  | Append_write
  | Rewrite_write

type posts_unsettled_write = {
  expected : posts_source_observation;
  kind : posts_unsettled_write_kind;
}

type posts_source_state =
  | Posts_unobserved
  | Posts_readable of {
      observation : posts_source_observation;
      rows : post Board_row_index.t;
      diagnostics : posts_source_diagnostic list;
    }
  | Posts_refused of {
      last_observed : posts_source_history;
      failure : posts_source_failure;
      diagnostics : posts_source_diagnostic list;
      seen : Source_file.seen;
    }
  | Posts_unsettled of {
      last_observed : posts_source_history;
      failure : posts_source_failure;
      pending : posts_unsettled_write;
      diagnostics : posts_source_diagnostic list;
    }

type posts_write_outcome =
  | Posts_written of { diagnostics : posts_source_diagnostic list }
  | Posts_not_written of {
      failure : posts_source_failure;
      diagnostics : posts_source_diagnostic list;
    }
  | Posts_write_unknown of {
      failure : posts_source_failure;
      diagnostics : posts_source_diagnostic list;
    }

type posts_source_read =
  | Posts_complete of {
      observation : posts_source_observation;
      posts : post list;
      rows : post Board_row_index.t;
      diagnostics : posts_source_diagnostic list;
      entries : Source_file.entries;
    }
  | Posts_partial of {
      observation : posts_source_observation;
      posts : post list;
      errors : posts_row_error list;
      diagnostics : posts_source_diagnostic list;
      entries : Source_file.entries;
    }
  | Posts_unavailable of {
      failure : posts_source_failure;
      diagnostics : posts_source_diagnostic list;
      seen : Source_file.seen;
    }

type posts_source_io = {
  posts : Fs_compat.private_jsonl_transaction_io_for_testing option;
}
(** Immutable real-transaction seam for the posts file. None selects
    production IO. *)

type comments_source_observation = {
  source_path : string;
  version : Fs_compat.Private_jsonl_version.t;
  workspace_observation : Board_workspace_binding.observation;
}

type comments_source_history =
  | No_comments_observation
  | Comments_observed of comments_source_observation
  | Comments_present_without_snapshot
(** A validated nonauthoritative read can prove Present without granting an
    exact snapshot for mutation. This still prevents later Missing from being
    treated as an uninitialized source. *)

type comments_row_error =
  | Invalid_comments_json of { line : int; detail : string }
  | Invalid_comments_row of { line : int }

type comments_source_stage =
  | Read_comments | Decode_comments | Encode_comments
  | Write_comments | Project_comments | Report_comments

type comments_source_diagnostic =
  | Comments_file_diagnostic of Fs_compat.private_jsonl_transaction_error
  | Comments_guard_diagnostic of Fs_compat.private_jsonl_guard_failure
  | Comments_workspace_diagnostic of Board_workspace_binding.rejection
  | Comments_display_diagnostic of Fs_compat.Private_jsonl_unique_fold.error
  | Comments_display_cleanup_diagnostic of Fs_compat.private_jsonl_operation_failure
  | Comments_raised_diagnostic of {
      stage : comments_source_stage;
      exception_ : exn;
      backtrace : Printexc.raw_backtrace;
    }

type comments_source_failure =
  | Comments_not_observed
  | Comments_rows_rejected of comments_row_error list
  | Comments_transaction_failed of Fs_compat.private_jsonl_transaction_error
  | Comments_missing
  | Comments_source_binding_mismatch
  | Comments_snapshot_stale
  | Comments_publication_pending
  | Comments_workspace_refused of Board_workspace_binding.rejection
  | Comments_raised of { exception_ : exn; backtrace : Printexc.raw_backtrace }
  | Comments_write_unknown of comments_source_failure
  (** An earlier write failed this way and may have reached the file. Only a
      restart reads the file again. *)

type comments_write_kind = Comments_append | Comments_rewrite

type comments_unsettled_write = {
  expected : comments_source_observation;
  kind : comments_write_kind;
}

type comments_publication = {
  observation : comments_source_observation;
  rows : comment Board_row_index.t;
  diagnostics : comments_source_diagnostic list;
}
(** The actual successful append receipt, retained before model publication.
    Only its owning store may acknowledge it after a normal publication or
    after recording the exact appended row's rejected-publication cleanup. *)

type comments_source_state =
  | Comments_unobserved
  | Comments_readable of comments_publication
  | Comments_publishing of comments_publication
  | Comments_refused of {
      last_observed : comments_source_history;
      failure : comments_source_failure;
      diagnostics : comments_source_diagnostic list;
      seen : Source_file.seen;
    }
  | Comments_unsettled of {
      pending : comments_unsettled_write;
      failure : comments_source_failure;
      diagnostics : comments_source_diagnostic list;
    }
(** [No_comments_observation] means this store has never observed this source.
    A first observed Missing source is legitimate empty input;
    losing a source this store observed Present is refused. This lifetime
    evidence does not prove absence across different processes. *)

type sub_boards_source_observation = {
  policy_path : string;
  policy_snapshot : Fs_compat.private_jsonl_snapshot;
  policy_workspace : Board_workspace_binding.observation;
}

type sub_boards_source_history =
  | No_policy_observation
  | Policy_observed of sub_boards_source_observation
  | Policy_present_without_snapshot

type sub_boards_row_error =
  | Invalid_policy_json of { line : int; detail : string }
  | Invalid_policy_row of { line : int }

type sub_boards_source_diagnostic =
  | Policy_file_diagnostic of Fs_compat.private_jsonl_transaction_error
  | Policy_workspace_diagnostic of Board_workspace_binding.rejection
  | Policy_raised_diagnostic of {
      exception_ : exn;
      backtrace : Printexc.raw_backtrace;
    }

type sub_boards_source_failure =
  | Policy_not_observed
  | Policy_rows_rejected of sub_boards_row_error list
  | Policy_transaction_failed of Fs_compat.private_jsonl_transaction_error
  | Policy_missing
  | Policy_binding_mismatch
  | Policy_publication_pending
  | Policy_workspace_refused of Board_workspace_binding.rejection
  | Policy_raised of { exception_ : exn; backtrace : Printexc.raw_backtrace }

type sub_boards_write_kind = Policy_append | Policy_rewrite

type sub_boards_pending_write = {
  policy_before : sub_boards_source_observation;
  policy_kind : sub_boards_write_kind;
  policy_intended_content : Fs_compat.Private_jsonl_content.t;
}

type sub_boards_publication = {
  policy_after : sub_boards_source_observation;
  policy_cleanup : sub_boards_source_diagnostic list;
}

type sub_boards_source_state =
  | Policy_unobserved
  | Policy_readable of sub_boards_source_observation
  | Policy_publishing of sub_boards_publication
  | Policy_refused of {
      policy_history : sub_boards_source_history;
      policy_failure : sub_boards_source_failure;
      policy_diagnostics : sub_boards_source_diagnostic list;
      policy_seen : Source_file.seen;
    }
  | Policy_unsettled of {
      policy_pending : sub_boards_pending_write;
      policy_failure : sub_boards_source_failure;
      policy_diagnostics : sub_boards_source_diagnostic list;
    }
(** Policy authority belongs to persist_mutex. Unknown writes and interrupted
    model publication remain fail-stop for this store, with the exact pending
    bytes or known-success receipt retained. Only a fresh store can reload
    them. This is not multi-source crash recovery; see #26378. *)

type reactions_source_observation = {
  reaction_path : string;
  reaction_snapshot : Fs_compat.private_jsonl_snapshot;
  reaction_workspace : Board_workspace_binding.observation;
}

type reactions_source_history =
  | No_reactions_observation
  | Reactions_observed of reactions_source_observation
  | Reactions_present_without_snapshot

type reactions_row_error =
  | Invalid_reaction_json of { line : int; detail : string }
  | Invalid_reaction_row of { line : int }

type reactions_source_diagnostic =
  | Reaction_file_diagnostic of Fs_compat.private_jsonl_transaction_error
  | Reaction_guard_diagnostic of Fs_compat.private_jsonl_guard_failure
  | Reaction_workspace_diagnostic of Board_workspace_binding.rejection
  | Reaction_raised_diagnostic of {
      exception_ : exn;
      backtrace : Printexc.raw_backtrace;
    }
  | Reaction_projection_diagnostic of board_error

type reactions_source_failure =
  | Reactions_not_observed
  | Reactions_rows_rejected of reactions_row_error list
  | Reactions_transaction_failed of Fs_compat.private_jsonl_transaction_error
  | Reactions_missing
  | Reactions_binding_mismatch
  | Reactions_publication_pending
  | Reactions_workspace_refused of Board_workspace_binding.rejection
  | Reactions_raised of { exception_ : exn; backtrace : Printexc.raw_backtrace }

type reactions_pending_write = {
  reaction_before : reactions_source_observation;
  reaction_intended_content : Fs_compat.Private_jsonl_content.t;
}

type reactions_publication = {
  reaction_after : reactions_source_observation;
  reaction_cleanup : reactions_source_diagnostic list;
}

type reactions_source_state =
  | Reactions_unobserved
  | Reactions_readable of reactions_source_observation
  | Reactions_publishing of reactions_publication
  | Reactions_refused of {
      reaction_history : reactions_source_history;
      reaction_failure : reactions_source_failure;
      reaction_diagnostics : reactions_source_diagnostic list;
      reaction_seen : Source_file.seen;
    }
  | Reactions_unsettled of {
      reaction_pending : reactions_pending_write;
      reaction_failure : reactions_source_failure;
      reaction_diagnostics : reactions_source_diagnostic list;
    }
(** Reaction authority belongs to persist_mutex. Known file success remains owned
    until model publication is acknowledged. Unknown writes and unfinished
    publication require a fresh store; an ordinary reload cannot clear them. *)


type deletion_outcome =
  | Durable_deletion
  | Deletion_decision_pending of string
  | Deletion_persistence_pending of string
(** Decision_pending does not establish model application. Persistence_pending
    does; neither authorizes replay or claims durable completion. *)

type sub_board_deletion_authorization =
  | Operator_sub_board_deletion
  | Owner_sub_board_deletion of Agent_id.t
(** Authority supplied by the calling boundary, never decoded from a marker. *)

type deletion_operation =
  | Delete_post of {
      deleted_post : Post_id.t;
      deleted_comments : Comment_id.t list;
    }
  | Delete_sub_board of {
      deleted_sub_board : Sub_board_id.t;
      deleted_slug : string;
      unlinked_posts : Post_id.t list;
    }

type deletion_plan = {
  decision_id : Deletion_id.t;
  operation : deletion_operation;
}
(** Fixed original identities. Recovery never expands the selected children or
    posts by looking up a slug again. Later boards and posts remain outside it. *)

type deletion_observation = {
  decision_path : string;
  decision_snapshot : Fs_compat.private_jsonl_snapshot;
  decision_workspace : Board_workspace_binding.observation;
}

type deletion_diagnostic =
  | Deletion_file_diagnostic of Fs_compat.private_jsonl_transaction_error
  | Deletion_guard_diagnostic of Fs_compat.private_jsonl_guard_failure
  | Deletion_workspace_diagnostic of Board_workspace_binding.rejection
  | Deletion_raised_diagnostic of {
      exception_ : exn; backtrace : Printexc.raw_backtrace;
    }

type deletion_failure =
  | Deletion_invalid_decision of string
  | Deletion_transaction_failed of Fs_compat.private_jsonl_transaction_error
  | Deletion_workspace_refused of Board_workspace_binding.rejection
  | Deletion_marker_missing
  | Deletion_binding_mismatch
  | Deletion_projection_rejected of board_error
  | Deletion_raised of { exception_ : exn; backtrace : Printexc.raw_backtrace }

type deletion_receipt = {
  decision : deletion_plan;
  decision_after : deletion_observation;
  decision_cleanup : deletion_diagnostic list;
}
(** Known durable marker publication, retained before any model change. *)

type deletion_progress =
  | Decision_recorded
  | Model_applied
  | Sources_uncertain
  | Sources_written
(** Sources_uncertain retains an unknown source effect and requires fresh-store
    recovery. Same-store reload and ordinary flush do not replay that effect.
    Sources_written means no file still holds a row the recorded operation
    removed: every file that did has a known durable rewrite. *)

type deletion_work = {
  decision_receipt : deletion_receipt;
  deletion_progress : deletion_progress;
  deletion_last_failure : deletion_failure option;
  deletion_diagnostics : deletion_diagnostic list;
}

type deletion_attempt =
  | Recording_decision of deletion_plan
  | Retiring_decision of deletion_receipt

type deletion_state =
  | Deletion_unobserved
  | Deletion_readable of {
      observation : deletion_observation;
      plan : deletion_plan option;
      diagnostics : deletion_diagnostic list;
    }
  | Deletion_pending of deletion_work
  | Deletion_unsettled of {
      before : deletion_observation;
      attempt : deletion_attempt;
      intended_content : Fs_compat.Private_jsonl_content.t;
      failure : deletion_failure;
      diagnostics : deletion_diagnostic list;
    }
  | Deletion_refused of {
      last_observed : deletion_observation option;
      read_entries : Source_file.seen option;
      failure : deletion_failure;
      diagnostics : deletion_diagnostic list;
    }
  | Deletion_projection_failed of {
      receipt : deletion_receipt;
      exception_ : exn;
      backtrace : Printexc.raw_backtrace;
    }
(** Sole deletion owner under persist_mutex. Ordinary flush/reload cannot settle
    an unknown record/retirement or an exceptional model publication. A fresh
    initializer durably fences an observed decision before applying its fixed
    IDs to fresh complete models. All selected known writes precede retirement. *)

type votes_source_observation = {
  vote_path : string;
  vote_snapshot : Fs_compat.private_jsonl_snapshot;
  vote_workspace : Board_workspace_binding.observation;
}

type votes_source_history =
  | No_votes_observation
  | Votes_observed of votes_source_observation
  | Votes_present_without_snapshot

type votes_row_error =
  | Invalid_vote_json of { line : int; detail : string }
  | Invalid_vote_row of { line : int }

type votes_source_diagnostic =
  | Vote_file_diagnostic of Fs_compat.private_jsonl_transaction_error
  | Vote_guard_diagnostic of Fs_compat.private_jsonl_guard_failure
  | Vote_workspace_diagnostic of Board_workspace_binding.rejection
  | Vote_raised_diagnostic of {
      exception_ : exn;
      backtrace : Printexc.raw_backtrace;
    }
  | Vote_projection_diagnostic of board_error

type votes_source_failure =
  | Votes_not_observed
  | Votes_rows_rejected of votes_row_error list
  | Votes_transaction_failed of Fs_compat.private_jsonl_transaction_error
  | Votes_missing
  | Votes_binding_mismatch
  | Votes_publication_pending
  | Votes_workspace_refused of Board_workspace_binding.rejection
  | Votes_raised of { exception_ : exn; backtrace : Printexc.raw_backtrace }

type votes_write_kind = Vote_append | Vote_rewrite

type votes_pending_write = {
  vote_before : votes_source_observation;
  vote_kind : votes_write_kind;
  vote_intended_content : Fs_compat.Private_jsonl_content.t;
}

type votes_publication = {
  vote_after : votes_source_observation;
  vote_cleanup : votes_source_diagnostic list;
}

type votes_source_state =
  | Votes_unobserved
  | Votes_readable of votes_source_observation
  | Votes_publishing of votes_publication
  | Votes_refused of {
      vote_history : votes_source_history;
      vote_failure : votes_source_failure;
      vote_diagnostics : votes_source_diagnostic list;
      vote_seen : Source_file.seen;
    }
  | Votes_unsettled of {
      vote_pending : votes_pending_write;
      vote_failure : votes_source_failure;
      vote_diagnostics : votes_source_diagnostic list;
    }
(** Vote authority belongs to persist_mutex. Known file success remains owned
    until model publication is acknowledged. Unknown writes and unfinished
    publication require a fresh store; an ordinary reload cannot clear them. *)

module Rewrites = struct
  type file = Posts | Comments | Votes | Reactions | Sub_boards
  include Set.Make (struct type t = file let compare = Stdlib.compare end)
end

(** What the sweeper knows about the rows in memory that can expire. *)
type next_expiry =
  | Expiry_unscanned
      (** Rows came from a file since the last scan, so nothing is known. *)
  | Expires_no_earlier_than of float
      (** No row expires before this time; [infinity] when no row can. *)

type store = {
  (** Canonical posts observation/refusal/uncertainty, owned by persist_mutex.
      Successful loads and writes advance it. A post in memory can be ahead of
      its row in the counts and the activity time, which loading works out. *)
  mutable posts_source : posts_source_state;
  posts_source_io : posts_source_io;
  (** Source authority is owned by persist_mutex. *)
  mutable comments_source : comments_source_state;
  comments_source_io : Fs_compat.private_jsonl_transaction_io_for_testing option;
  mutable sub_boards_source : sub_boards_source_state;
  sub_boards_source_io : Fs_compat.private_jsonl_transaction_io_for_testing option;
  (** Vote-file observation and unfinished effects are owned by persist_mutex. *)
  mutable votes_source : votes_source_state;
  votes_source_io : Fs_compat.private_jsonl_transaction_io_for_testing option;
  (** None selects production vote-file IO. *)
  mutable reactions_source : reactions_source_state;
  reactions_source_io : Fs_compat.private_jsonl_transaction_io_for_testing option;
  deletion_source_io : Fs_compat.private_jsonl_transaction_io_for_testing option;
  mutable workspace_binding: Board_workspace_binding.t;
  posts: (string, post) Hashtbl.t;
  comments: (string, comment) Hashtbl.t;
  (* #10086: value carries [(direction, cast_ts)] so a rewrite of
     the ledger persists the original vote timestamp
     instead of overwriting it with the wall clock.
     The float is Unix seconds at which the vote was first cast,
     or the flip time on a direction change. *)
  vote_log: (string, vote_direction * float) Hashtbl.t;
  post_count: int ref;
  mutable last_sweep: float;
  mutable next_expiry: next_expiry;
  mutex: Eio.Mutex.t;
  persist_mutex: Eio.Mutex.t;
  (* Phase 2 caches *)
  mutable karma_cache: ((string * int) list * (string * (string * int) list) list) option;       (** None = stale *)
  mutable hot_post_index: Hot_post_set.t;                 (** Incremental immutable Hot index *)
  mutable updated_post_index: Updated_post_set.t;         (** Incremental observation cursor index *)
  mutable recent_post_index: Recent_post_set.t;           (** Incremental immutable Recent index *)
  mutable recent_posts_by_author: Recent_post_set.t Author_map.t; (** The Recent index of each author *)
  comments_by_post: (string, string list) Hashtbl.t;      (** post_id -> comment_id list *)
  reactions: (string, reaction) Hashtbl.t;                 (** unique target/user/emoji reactions *)
  mutable rewrites_due: Rewrites.t;                        (** Files that hold a row that has to go *)
  mutable deletion_state: deletion_state;
  mutable last_flush: float;                               (** When a flush was last asked for *)
  flusher_inbox: flusher_msg Eio.Stream.t;
  flusher_inbox_capacity: int;
  sub_boards: (string, sub_board) Hashtbl.t;               (** sub_board_id -> sub_board *)
  sub_boards_by_slug: (string, string) Hashtbl.t;          (** slug -> sub_board_id *)
  (* Real secondary index for origin lookup, mirroring
     [sub_boards_by_slug]. Maintained on create and rebuilt on load (derive-on-
     load, no separately-persisted SSOT). Never a meta_json substring scan. *)
  posts_by_turn_ref: (string, string) Hashtbl.t;           (** Turn_ref.to_string -> post_id *)
}
