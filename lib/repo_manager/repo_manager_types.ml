type repository_id = string
[@@deriving yojson, show, eq]

(* Git gets the address and the branch of a repository as an argument of its
   own. The reason does not name the field: the reader that holds the text
   knows where it stands. *)
let git_argument_of_string raw =
  let text = String.trim raw in
  if String.equal text "" then Error "must not be blank"
  else if String.contains text '\000' then Error "contains an invalid NUL byte"
  else if Char.equal text.[0] '-' then Error "must not start with '-'"
  else Ok text
;;

module Git_url = struct
  type t = string

  let of_string = git_argument_of_string
end

module Branch = struct
  type t = string

  let of_string = git_argument_of_string
  let equal = String.equal
end

module Commit_id = struct
  type t = string

  let of_string value =
    if (String.length value = 40 || String.length value = 64)
       && String.for_all (function '0' .. '9' | 'a' .. 'f' -> true | _ -> false) value
    then Some value
    else None
  ;;

  let equal = String.equal
end

module Sync_interval = struct
  type t = int

  let zero = 0
  let default = 300
  let of_int seconds = if seconds < 0 then Error "must be >= 0" else Ok seconds
end

type repository_status =
  | Active
  | Paused
  | Cloning
  | Error of string
[@@deriving yojson, show, eq]

(* The word a client reads a repository's status by, and the reading back.
   The HTTP route spelled these four in a match of its own and the TUI
   matched the strings back, so the reason [Error] carries was written to the
   wire beside the word and read by nobody: a repository whose clone or fetch
   failed said "error" on the Workspace surface with the cause nowhere on it.
   One table here means a status added to this type cannot reach the wire
   unnamed, and the reading takes the reason with the word. *)
let status_wire_name = function
  | Active -> "active"
  | Paused -> "paused"
  | Cloning -> "cloning"
  | Error _ -> "error"
;;

let status_error_message = function
  | Error message -> Some message
  | Active | Paused | Cloning -> None
;;

type repository = {
  id : repository_id;
  name : string;
  url : Git_url.t;
  local_path : string;
  aliases : string list;
  default_branch : Branch.t option;
  keepers : string list;
  status : repository_status;
  auto_sync : bool;
  sync_interval : Sync_interval.t;
  created_at : int64;
  updated_at : int64;
}

(* [Otoml.t] is a 3rd-party closed variant with 12 value constructors;
   the on-disk config loaders in this library only ever distinguish
   "table-shaped" (TomlTable / TomlInlineTable) from everything else.
   Enumerating the other 10 once here satisfies warning 4 and means an
   [otoml] version bump that adds a value constructor breaks exactly this
   site instead of several config loaders. *)