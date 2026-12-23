type reason =
  | Meta_read_failed of string
  | Row_raised of string

type t = {
  name : string;
  reason : reason;
}

let reason_word = function
  | Meta_read_failed _ -> "meta_read_failed"
  | Row_raised _ -> "row_raised"

let reason_detail = function
  | Meta_read_failed detail | Row_raised detail -> detail

let to_json { name; reason } =
  `Assoc
    [ "name", `String name
    ; "reason", `String (reason_word reason)
    ; "detail", `String (reason_detail reason)
    ]

let section_field = "unread"

type listing =
  | Not_listed
  | Listed
  | Unreadable of string

let listing_field = "listing"

let listing_to_json = function
  | Not_listed -> `Assoc [ "state", `String "not_listed" ]
  | Listed -> `Assoc [ "state", `String "listed" ]
  | Unreadable detail ->
    `Assoc [ "state", `String "unreadable"; "detail", `String detail ]
