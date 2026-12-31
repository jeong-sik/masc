type http_port = int

let http_port n = if n > 0 && n <= 65535 then Some n else None

type unreadable =
  | Not_toml of string
  | Not_a_port

let read_http_port text =
  match Otoml.Parser.from_string_result text with
  | Error reason -> Error (Not_toml reason)
  | Ok document ->
    (match Otoml.find_opt document (fun value -> value) [ "server" ] with
     | None -> Ok None
     | Some (Otoml.TomlTable fields | Otoml.TomlInlineTable fields) ->
       (match List.assoc_opt "http_port" fields with
        | None -> Ok None
        | Some (Otoml.TomlInteger n) ->
          (match http_port n with
           | Some port -> Ok (Some port)
           | None -> Error Not_a_port)
        | Some (Otoml.TomlString _)
        | Some (Otoml.TomlFloat _)
        | Some (Otoml.TomlBoolean _)
        | Some (Otoml.TomlOffsetDateTime _)
        | Some (Otoml.TomlLocalDateTime _)
        | Some (Otoml.TomlLocalDate _)
        | Some (Otoml.TomlLocalTime _)
        | Some (Otoml.TomlArray _)
        | Some (Otoml.TomlTable _)
        | Some (Otoml.TomlInlineTable _)
        | Some (Otoml.TomlTableArray _) -> Error Not_a_port)
     | Some (Otoml.TomlString _)
     | Some (Otoml.TomlInteger _)
     | Some (Otoml.TomlFloat _)
     | Some (Otoml.TomlBoolean _)
     | Some (Otoml.TomlOffsetDateTime _)
     | Some (Otoml.TomlLocalDateTime _)
     | Some (Otoml.TomlLocalDate _)
     | Some (Otoml.TomlLocalTime _)
     | Some (Otoml.TomlArray _)
     | Some (Otoml.TomlTableArray _) -> Error Not_a_port)
;;

let shipped_http_port () =
  match Embedded_config.read Common.workspace_connection_file with
  | None -> None
  | Some text ->
    (match read_http_port text with
     | Ok port -> port
     | Error (Not_toml _ | Not_a_port) -> None)
;;
