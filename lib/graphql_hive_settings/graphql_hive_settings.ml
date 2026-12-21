let table = Runtime_toml_namespace.(key Graphql_hive)
let target_key = "target"

module Target = struct
  type t = string

  (* 8-4-4-4-12: 36 characters with a hyphen at each of these offsets. *)
  let uuid_length = 36
  let hyphen_offsets = [ 8; 13; 18; 23 ]

  let hex = function
    | '0' .. '9' | 'a' .. 'f' | 'A' .. 'F' -> true
    | _ -> false
  ;;

  let parse text =
    let rec shaped i =
      i = uuid_length
      || ((if List.mem i hyphen_offsets then Char.equal text.[i] '-' else hex text.[i])
          && shaped (i + 1))
    in
    if String.length text = uuid_length && shaped 0 then Some text else None
  ;;

  let to_string t = t
end

module Http_url = struct
  type t = string

  (* The token goes in a header, so it travels only over TLS. Plain http
     is for a registry on this machine: a local Hive or a test server. *)
  let parse text =
    let uri = Uri.of_string text in
    match Uri.scheme uri, Uri.host uri with
    | Some "https", Some host when String.length host > 0 -> Some text
    | Some "http", Some host when Host_address.is_loopback_host host -> Some text
    | Some _, Some _ | Some _, None | None, Some _ | None, None -> None
  ;;

  let to_string t = t
end

type key =
  | Registry_url
  | Publish_retry_seconds
  | Publish_timeout_seconds
  | Usage_url
  | Usage_interval_seconds
  | Usage_buffer_records
  | Usage_buffer_bytes
  | Usage_client_max_bytes
  | Usage_timeout_seconds
  | Cdn_timeout_seconds
  | Cdn_found_entries
  | Cdn_missing_entries
[@@deriving enumerate]

let key_name = function
  | Registry_url -> "registry_url"
  | Publish_retry_seconds -> "publish_retry_seconds"
  | Publish_timeout_seconds -> "publish_timeout_seconds"
  | Usage_url -> "usage_url"
  | Usage_interval_seconds -> "usage_interval_seconds"
  | Usage_buffer_records -> "usage_buffer_records"
  | Usage_buffer_bytes -> "usage_buffer_bytes"
  | Usage_client_max_bytes -> "usage_client_max_bytes"
  | Usage_timeout_seconds -> "usage_timeout_seconds"
  | Cdn_timeout_seconds -> "cdn_timeout_seconds"
  | Cdn_found_entries -> "cdn_found_entries"
  | Cdn_missing_entries -> "cdn_missing_entries"
;;

type problem =
  | Missing
  | Not_positive_integer
  | Not_http_url

type key_problem =
  { key : key
  ; problem : problem
  }

type 'a feature =
  | On of 'a
  | Off of key_problem * key_problem list

type publish =
  { registry_url : Http_url.t
  ; retry_seconds : int
  ; timeout_seconds : int
  }

type usage =
  { usage_url : Http_url.t
  ; interval_seconds : int
  ; buffer_records : int
  ; buffer_bytes : int
  ; client_max_bytes : int
  ; send_timeout_seconds : int
  }

type cdn_lookup =
  { fetch_timeout_seconds : int
  ; found_entries : int
  ; missing_entries : int
  }

type configured =
  { target : Target.t
  ; publish : publish feature
  ; usage : usage feature
  ; cdn_lookup : cdn_lookup feature
  ; ignored_keys : string list
  }

type refusal =
  | Not_a_table
  | Target_missing
  | Target_not_uuid
  | Unreadable of string

type t =
  | Absent
  | Refused of refusal
  | Configured of configured

(* A feature's keys are read together so its state names every refused one:
   [and+] keeps the problems of both sides, the first one first. *)
type 'a read = ('a, key_problem * key_problem list) result

let ( let+ ) (r : 'a read) f : 'b read = Result.map f r

let ( and+ ) (a : 'a read) (b : 'b read) : ('a * 'b) read =
  match a, b with
  | Ok x, Ok y -> Ok (x, y)
  | Error e, Ok _ | Ok _, Error e -> Error e
  | Error (first, rest), Error (other, others) -> Error (first, rest @ (other :: others))
;;

let feature : 'a read -> 'a feature = function
  | Ok value -> On value
  | Error (first, rest) -> Off (first, rest)
;;

let positive entries key : int read =
  match List.assoc_opt (key_name key) entries with
  | None -> Error ({ key; problem = Missing }, [])
  | Some (Otoml.TomlInteger n) when n > 0 -> Ok n
  | Some
      ( Otoml.TomlInteger _ | Otoml.TomlString _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
      | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
      | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlTableArray _ | Otoml.TomlTable _
      | Otoml.TomlInlineTable _ ) -> Error ({ key; problem = Not_positive_integer }, [])
;;

let http_url entries key : Http_url.t read =
  let refused = Error ({ key; problem = Not_http_url }, []) in
  match List.assoc_opt (key_name key) entries with
  | None -> Error ({ key; problem = Missing }, [])
  | Some (Otoml.TomlString text) -> Option.fold ~none:refused ~some:Result.ok (Http_url.parse text)
  | Some
      ( Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
      | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
      | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlTableArray _ | Otoml.TomlTable _
      | Otoml.TomlInlineTable _ ) -> refused
;;

let publish entries =
  feature
    (let+ registry_url = http_url entries Registry_url
     and+ retry_seconds = positive entries Publish_retry_seconds
     and+ timeout_seconds = positive entries Publish_timeout_seconds in
     { registry_url; retry_seconds; timeout_seconds })
;;

let usage entries =
  feature
    (let+ usage_url = http_url entries Usage_url
     and+ interval_seconds = positive entries Usage_interval_seconds
     and+ buffer_records = positive entries Usage_buffer_records
     and+ buffer_bytes = positive entries Usage_buffer_bytes
     and+ client_max_bytes = positive entries Usage_client_max_bytes
     and+ send_timeout_seconds = positive entries Usage_timeout_seconds in
     { usage_url
     ; interval_seconds
     ; buffer_records
     ; buffer_bytes
     ; client_max_bytes
     ; send_timeout_seconds
     })
;;

let cdn_lookup entries =
  feature
    (let+ fetch_timeout_seconds = positive entries Cdn_timeout_seconds
     and+ found_entries = positive entries Cdn_found_entries
     and+ missing_entries = positive entries Cdn_missing_entries in
     { fetch_timeout_seconds; found_entries; missing_entries })
;;

let known_keys = target_key :: List.map key_name all_of_key

let of_entries entries =
  let target =
    match List.assoc_opt target_key entries with
    | None -> Error Target_missing
    | Some (Otoml.TomlString text) ->
      Option.to_result ~none:Target_not_uuid (Target.parse text)
    | Some
        ( Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
        | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
        | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlTableArray _
        | Otoml.TomlTable _ | Otoml.TomlInlineTable _ ) -> Error Target_not_uuid
  in
  match target with
  | Error refusal -> Refused refusal
  | Ok target ->
    Configured
      { target
      ; publish = publish entries
      ; usage = usage entries
      ; cdn_lookup = cdn_lookup entries
      ; ignored_keys =
          List.filter_map
            (fun (key, _) -> if List.mem key known_keys then None else Some key)
            entries
      }
;;

let of_toml toml =
  match Otoml.find_opt toml Fun.id [ table ] with
  | None -> Absent
  | Some (Otoml.TomlTable entries | Otoml.TomlInlineTable entries) -> of_entries entries
  | Some
      ( Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
      | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
      | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlTableArray _ ) ->
    Refused Not_a_table
;;

let of_text text =
  match Otoml_strings.parse text with
  | Ok toml -> of_toml toml
  | Error reason -> Refused (Unreadable reason)
;;

let dotted key = table ^ "." ^ key

let refusal_line = function
  | Not_a_table -> Printf.sprintf "[%s] is not a table; every Hive feature is off" table
  | Target_missing ->
    Printf.sprintf "%s is missing; every Hive feature is off" (dotted target_key)
  | Target_not_uuid ->
    Printf.sprintf "%s is not a UUID; every Hive feature is off" (dotted target_key)
  | Unreadable reason ->
    Printf.sprintf "runtime.toml could not be read (%s); every Hive feature is off" reason
;;

let problem_line ~feature { key; problem } =
  let what =
    match problem with
    | Missing -> "is missing"
    | Not_positive_integer -> "is not a positive integer"
    | Not_http_url -> "is not an https URL with a host, or an http URL to this machine"
  in
  Printf.sprintf "%s %s; Hive %s is off" (dotted (key_name key)) what feature
;;

let feature_lines ~feature = function
  | On _ -> []
  | Off (first, rest) -> List.map (problem_line ~feature) (first :: rest)
;;

let problems = function
  | Absent -> []
  | Refused refusal -> [ refusal_line refusal ]
  | Configured { target = _; publish; usage; cdn_lookup; ignored_keys } ->
    feature_lines ~feature:"schema publish" publish
    @ feature_lines ~feature:"usage reporting" usage
    @ feature_lines ~feature:"CDN lookup" cdn_lookup
    @ List.map
        (fun key -> Printf.sprintf "%s is not a Hive setting; it changes nothing" (dotted key))
        ignored_keys
;;

let current_settings : t option Atomic.t = Atomic.make None
let install settings = Atomic.set current_settings (Some settings)
let current () = Atomic.get current_settings
