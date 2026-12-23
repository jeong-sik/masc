let name = function
  | Otoml.TomlString _ -> "string"
  | Otoml.TomlInteger _ -> "integer"
  | Otoml.TomlFloat _ -> "float"
  | Otoml.TomlBoolean _ -> "boolean"
  | Otoml.TomlOffsetDateTime _ -> "offset datetime"
  | Otoml.TomlLocalDateTime _ -> "local datetime"
  | Otoml.TomlLocalDate _ -> "local date"
  | Otoml.TomlLocalTime _ -> "local time"
  | Otoml.TomlArray _ -> "array"
  | Otoml.TomlTable _ -> "table"
  | Otoml.TomlInlineTable _ -> "inline table"
  | Otoml.TomlTableArray _ -> "array of tables"
;;
