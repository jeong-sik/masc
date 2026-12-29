type t =
  | Plain
  | Csv
  | Tsv
  | Markdown
  | Json
  | Yaml
  | Toml
[@@deriving enumerate]

let wire_mime = function
  | Plain -> "text/plain"
  | Csv -> "text/csv"
  | Tsv -> "text/tab-separated-values"
  | Markdown -> "text/markdown"
  | Json -> "application/json"
  | Yaml -> "text/yaml"
  | Toml -> "application/toml"
;;

let of_mime = function
  | "text/plain" -> Some Plain
  | "text/csv" | "application/csv" -> Some Csv
  | "text/tab-separated-values" -> Some Tsv
  | "text/markdown" | "text/x-markdown" -> Some Markdown
  | "application/json" -> Some Json
  | "text/yaml" | "application/yaml" | "text/x-yaml" | "application/x-yaml" -> Some Yaml
  | "application/toml" -> Some Toml
  (* A JSON Lines stream need not be a single JSON document. Preserve
     its line boundaries, just as for logs, patches and subtitles. *)
  | "application/x-ndjson" | "application/jsonl" | "text/x-log"
  | "text/x-diff" | "text/x-patch" | "text/vtt" | "text/calendar" -> Some Plain
  (* Source code. The names are the ones freedesktop shared-mime-info and
     IANA give these languages; JavaScript is absent because its MIME types
     are refused as active content. *)
  | "text/x-python"
  | "text/x-c"
  | "text/x-csrc"
  | "text/x-chdr"
  | "text/x-c++src"
  | "text/x-c++hdr"
  | "text/x-java"
  | "text/x-go"
  | "text/rust"
  | "text/x-ocaml"
  | "text/x-ruby"
  | "text/x-shellscript"
  | "application/x-shellscript"
  | "application/x-sh"
  | "application/sql" -> Some Plain
  | _ -> None
;;

let extension = function
  | Plain -> ".txt"
  | Csv -> ".csv"
  | Tsv -> ".tsv"
  | Markdown -> ".md"
  | Json -> ".json"
  | Yaml -> ".yaml"
  | Toml -> ".toml"
;;

let of_extension = function
  | ".markdown" -> Some Markdown
  | ".yml" -> Some Yaml
  | ext -> List.find_opt (fun format -> String.equal (extension format) ext) all
;;

type body_fault =
  | Not_utf8
  | Control_byte of { offset : int }

let is_binary_control = function
  | '\t' | '\n' | '\r' | '\x0c' -> false
  | c -> Char.code c < 0x20 || Char.equal c '\x7f'
;;

let body_fault bytes =
  if not (String.is_valid_utf_8 bytes)
  then Some Not_utf8
  else (
    let length = String.length bytes in
    let rec scan offset =
      if offset >= length
      then None
      else if is_binary_control bytes.[offset]
      then Some (Control_byte { offset })
      else scan (offset + 1)
    in
    scan 0)
;;

let utf8_bom = "\xef\xbb\xbf"

let strip_utf8_bom bytes =
  if String.starts_with ~prefix:utf8_bom bytes
  then (
    let bom_length = String.length utf8_bom in
    String.sub bytes bom_length (String.length bytes - bom_length))
  else bytes
;;
